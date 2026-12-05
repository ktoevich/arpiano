import Foundation
import Combine
import CoreGraphics
import ARKit
import RealityKit
import UIKit

/// A fingertip marker drawn over the camera image.
struct FingerDot: Identifiable {
    enum Level {
        case away      // not over the keyboard / no depth
        case hovering  // over the keyboard, lifted
        case near      // close to the surface
        case pressed   // holding a key
    }
    let id: String
    /// View-normalized position (0…1, origin top-left).
    let point: CGPoint
    let level: Level
    /// Depth reading at the fingertip relative to the surface, millimetres.
    let heightMM: Int?
}

/// Published separately from the coordinator so 60 Hz marker updates
/// redraw only the overlay, not the whole UI.
final class FingerOverlayModel: ObservableObject {
    @Published var dots: [FingerDot] = []
}

/// Persistent user settings.
private enum Store {
    static let defaults = UserDefaults.standard

    static func float(_ key: String, _ fallback: Float) -> Float {
        return defaults.object(forKey: key) == nil ? fallback : defaults.float(forKey: key)
    }

    static func bool(_ key: String, _ fallback: Bool) -> Bool {
        return defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    static var preset: KeyboardLayoutPreset {
        return KeyboardLayoutPreset(rawValue: defaults.string(forKey: "preset") ?? "") ?? .keys25
    }

    static var timbre: InstrumentTimbre {
        return InstrumentTimbre(rawValue: defaults.string(forKey: "timbre") ?? "") ?? .grandPiano
    }

}

/// Connects ARKit, hand tracking, tap detection, audio and the UI.
/// Everything here runs on the main thread except the Vision/LiDAR work on `visionQueue`.
final class PianoAppCoordinator: NSObject, ObservableObject, ARSessionDelegate {

    // MARK: Published state

    @Published private(set) var placement: PlacementState = .searching
    @Published private(set) var statusText: String = "Запуск камеры…"
    @Published private(set) var statusIsGood: Bool = false
    @Published private(set) var widthCm: Float = 0.0
    @Published private(set) var isLogging: Bool = false
    /// CSV with the last recorded touch measurements, ready to be shared.
    @Published private(set) var logURL: URL?

    @Published var preset: KeyboardLayoutPreset = Store.preset {
        didSet {
            guard preset != oldValue else { return }
            Store.defaults.set(preset.rawValue, forKey: "preset")
            rebuildKeyboard()
        }
    }

    @Published var keyOpacity: Float = Store.float("keyOpacity", 0.6) {
        didSet {
            Store.defaults.set(keyOpacity, forKey: "keyOpacity")
            surface.board?.setOpacity(keyOpacity)
        }
    }

    /// Depth reading (mm relative to the surface) a fingertip must fall to to count as a touch.
    @Published var touchThresholdMM: Float = Store.float("contactLevelMM3", PianoAppCoordinator.defaultContactLevelMM) {
        didSet {
            Store.defaults.set(touchThresholdMM, forKey: "contactLevelMM3")
            tapDetector.contactThreshold = touchThresholdMM / 1000.0
        }
    }

    @Published var showFingers: Bool = Store.bool("showFingers", true) {
        didSet {
            Store.defaults.set(showFingers, forKey: "showFingers")
            if !showFingers { overlay.dots = [] }
        }
    }

    @Published var showHeights: Bool = Store.bool("showHeights", false) {
        didSet { Store.defaults.set(showHeights, forKey: "showHeights") }
    }

    @Published var handOcclusion: Bool = Store.bool("handOcclusion", true) {
        didSet {
            guard handOcclusion != oldValue else { return }
            Store.defaults.set(handOcclusion, forKey: "handOcclusion")
            surface.handOcclusion = handOcclusion
            surface.runSession(reset: false)
        }
    }

    @Published var timbre: InstrumentTimbre = Store.timbre {
        didSet {
            Store.defaults.set(timbre.rawValue, forKey: "timbre")
            audio.timbre = timbre
        }
    }

    @Published var volume: Float = Store.float("volume", 0.85) {
        didSet {
            Store.defaults.set(volume, forKey: "volume")
            audio.volume = volume
        }
    }

    @Published var trainer = MelodyTrainer() {
        didSet { updateGuideHighlight() }
    }

    // MARK: Components

    let overlay = FingerOverlayModel()
    let surface = ARSurfaceManager()
    private let audio = AudioEngine()
    private let pipeline = HandTouchPipeline()
    private var keyboardModel: PianoKeyboardModel
    private var tapDetector: TapDetector

    private let visionQueue = DispatchQueue(label: "com.arpiano.vision", qos: .userInteractive)
    private var isProcessingFrame = false

    // MARK: Touch-level state

    /// LiDAR-measured offset (m) of the real surface from the keyboard plane, smoothed.
    private var surfaceBias: Float = 0.0
    static let defaultContactLevelMM: Float = 11.0
    /// How far outside the key area (fraction of its width / depth) a finger still plays.
    private static let edgeToleranceU: Float = 0.02
    private static let edgeToleranceV: Float = 0.15

    private var trackingProblem: String? = "Запуск камеры…"
    private var sessionProblem: String?

    private var logLines: [String] = []
    private var logStart: TimeInterval?
    private var logRun = 0
    private static let logDuration: TimeInterval = 15.0

    private var screenTapNotes = Set<String>()
    private var observers: [NSObjectProtocol] = []

    // MARK: - Init

    override init() {
        let model = PianoKeyboardModel(preset: Store.preset)
        keyboardModel = model
        tapDetector = TapDetector(
            keyboard: model,
            contactThreshold: Store.float("contactLevelMM3", Self.defaultContactLevelMM) / 1000.0,
            hysteresis: 0.007
        )
        super.init()

        audio.timbre = timbre
        audio.volume = volume

        surface.handOcclusion = handOcclusion
        surface.setScale(Store.float("scale", 1.0))
        surface.setBoard(model: model, opacity: keyOpacity)
        widthCm = surface.widthMeters * 100.0

        surface.arView.session.delegate = self
        surface.runSession(reset: true)

        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            UIApplication.shared.isIdleTimerDisabled = true
            self?.audio.resume()
        })

        updateStatus()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Keyboard setup

    private func rebuildKeyboard() {
        silenceEverything()
        let model = PianoKeyboardModel(preset: preset)
        keyboardModel = model
        tapDetector.keyboard = model
        surface.setBoard(model: model, opacity: keyOpacity)
        widthCm = surface.widthMeters * 100.0
        updateGuideHighlight()
    }

    func setWidthCm(_ cm: Float) {
        guard let board = surface.board, board.baseWidth > 0 else { return }
        setScale(cm / 100.0 / board.baseWidth)
    }

    func setScale(_ scale: Float) {
        surface.setScale(scale)
        Store.defaults.set(surface.scale, forKey: "scale")
        widthCm = surface.widthMeters * 100.0
    }

    var scale: Float { surface.scale }

    var widthRangeCm: ClosedRange<Float> {
        let base = (surface.board?.baseWidth ?? 0.35) * 100.0
        return (base * ARSurfaceManager.minScale)...(base * ARSurfaceManager.maxScale)
    }

    // MARK: - Placement actions

    func placePiano() {
        guard surface.place() else { return }
        surfaceBias = 0.0
        syncPlacement()
    }

    func movePiano() {
        silenceEverything()
        surface.beginMove()
        syncPlacement()
    }

    func rotatePiano(by radians: Float) {
        surface.rotate(by: radians)
    }

    func flipPiano() {
        silenceEverything()
        surface.rotate(by: Float.pi)
    }

    func resetAR() {
        silenceEverything()
        sessionProblem = nil
        trackingProblem = "Запуск камеры…"
        surface.runSession(reset: true)
        syncPlacement()
    }

    private func syncPlacement() {
        let current = surface.state
        if current != placement {
            placement = current
            if current != .placed {
                overlay.dots = []
            }
        }
        updateStatus()
    }

    private func updateStatus() {
        let text: String
        var good = false

        if let problem = sessionProblem {
            text = problem
        } else if let problem = trackingProblem {
            text = problem
        } else {
            switch placement {
            case .searching:
                text = "Наведите центр экрана на стол"
            case .preview:
                text = "Поверхность найдена — нажмите «Поставить»"
                good = true
            case .placed:
                if isLogging {
                    text = "Запись диагностики — играйте как обычно…"
                } else {
                    text = surface.supportsSceneDepth
                        ? "Играйте пальцами по столу"
                        : "Нет LiDAR — играйте касаниями по экрану"
                }
                good = true
            }
        }

        if text != statusText { statusText = text }
        if good != statusIsGood { statusIsGood = good }
    }

    // MARK: - Screen touch

    func handleScreenTap(at point: CGPoint) {
        switch placement {
        case .searching:
            break
        case .preview:
            placePiano()
        case .placed:
            if let key = surface.key(atScreenPoint: point) {
                playFromScreen(key)
            }
        }
    }

    private func playFromScreen(_ key: PianoKey) {
        audio.noteOn(midiNote: key.midiNote, frequency: key.frequency, velocity: 0.8)
        surface.board?.setPressed(key.name, isPressed: true)
        screenTapNotes.insert(key.name)
        advanceTrainer(played: key.name)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self = self, self.screenTapNotes.remove(key.name) != nil else { return }
            // Leave the note alone if a real finger is holding the same key by now.
            guard !self.tapDetector.activeNotes.contains(key.name) else { return }
            self.audio.noteOff(midiNote: key.midiNote)
            self.surface.board?.setPressed(key.name, isPressed: false)
        }
    }

    private func silenceEverything() {
        _ = tapDetector.releaseAll()
        screenTapNotes.removeAll()
        audio.stopAllNotes()
        surface.board?.releaseAllKeys()
        overlay.dots = []
    }

    private func updateGuideHighlight() {
        surface.board?.setGuideNote(trainer.targetNote)
    }

    // MARK: - Diagnostic log

    /// Records every finger measurement for a few seconds of ordinary playing into a CSV
    /// file, so touch detection can be tuned from real sensor data.
    func startDiagnosticLog() {
        guard placement == .placed, surface.supportsSceneDepth, !isLogging else { return }
        logRun += 1
        let run = logRun
        logStart = nil
        logURL = nil
        logLines = [
            "# threshold_mm=\(touchThresholdMM) hysteresis_mm=\(tapDetector.hysteresis * 1000.0) "
                + "width_cm=\(widthCm)",
            "t,finger,u,v,raw_mm,height_mm,peak_mm,pressed,surface_bias_mm,event"
        ]
        isLogging = true
        updateStatus()

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.logDuration) { [weak self] in
            guard let self = self, self.logRun == run else { return }
            self.finishDiagnosticLog()
        }
    }

    private func finishDiagnosticLog() {
        guard isLogging else { return }
        isLogging = false

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("arpiano-touch-log.csv")
        let text = logLines.joined(separator: "\n") + "\n"
        logLines.removeAll()
        if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil {
            logURL = url
        }
        updateStatus()
    }

    private func log(_ result: HandFrameResult, raw: [String: Float], effective: [String: Float],
                     events: [PianoTapEvent]) {
        let start = logStart ?? result.timestamp
        logStart = start
        let time = String(format: "%.4f", result.timestamp - start)
        let bias = String(format: "%.1f", surfaceBias * 1000.0)
        let pressed = tapDetector.pressedFingerIds

        var eventText: [String: String] = [:]
        for event in events {
            let label = (event.type == .noteOn ? "on:" : "off:") + event.key.name
            eventText[event.fingerId] = eventText[event.fingerId].map { $0 + " " + label } ?? label
        }

        for finger in result.fingers {
            guard let u = finger.u, let v = finger.v,
                  let rawHeight = raw[finger.id], let height = effective[finger.id] else { continue }
            let level = tapDetector.strokePeak(for: finger.id) ?? height
            logLines.append(String(
                format: "%@,%@,%.3f,%.3f,%.1f,%.1f,%.1f,%d,%@,%@",
                time, finger.id, u, v, rawHeight * 1000.0, height * 1000.0, level * 1000.0,
                pressed.contains(finger.id) ? 1 : 0, bias, eventText[finger.id] ?? ""
            ))
            eventText[finger.id] = nil
        }
        // Events of fingers that are no longer measured (lost from view).
        for (id, label) in eventText {
            logLines.append("\(time),\(id),,,,,,0,\(bias),\(label)")
        }
    }

    // MARK: - ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        surface.updatePreview(frame: frame)
        if surface.state != placement {
            syncPlacement()
        }

        // Hand tracking only matters once the piano is on the table.
        guard placement == .placed, !isProcessingFrame else { return }

        let view = surface.arView
        let viewport = view.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        let interfaceOrientation = view.window?.windowScene?.interfaceOrientation ?? .landscapeRight

        let imageOrientation: CGImagePropertyOrientation
        switch interfaceOrientation {
        case .landscapeLeft: imageOrientation = .down
        case .portrait: imageOrientation = .right
        case .portraitUpsideDown: imageOrientation = .left
        default: imageOrientation = .up
        }

        let input = HandFrameInput(
            pixelBuffer: frame.capturedImage,
            depth: DepthSampler(frame: frame),
            orientation: imageOrientation,
            timestamp: frame.timestamp,
            piano: surface.pianoFrame
        )
        let displayTransform = frame.displayTransform(for: interfaceOrientation, viewportSize: viewport)

        isProcessingFrame = true
        visionQueue.async { [weak self] in
            guard let self = self else { return }
            let result = self.pipeline.process(input)
            DispatchQueue.main.async {
                self.isProcessingFrame = false
                self.apply(result, displayTransform: displayTransform)
            }
        }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        switch camera.trackingState {
        case .normal:
            trackingProblem = nil
        case .notAvailable:
            trackingProblem = "AR-трекинг недоступен"
        case .limited(let reason):
            switch reason {
            case .initializing:
                trackingProblem = "Инициализация — медленно поводите телефоном"
            case .relocalizing:
                trackingProblem = "Восстановление позиции — покажите камере стол"
            case .insufficientFeatures:
                trackingProblem = "Мало деталей или света в кадре"
            case .excessiveMotion:
                trackingProblem = "Слишком быстрое движение"
            @unknown default:
                trackingProblem = "Трекинг ограничен"
            }
        }
        updateStatus()
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        silenceEverything()
        if let arError = error as? ARError, arError.code == .cameraUnauthorized {
            sessionProblem = "Нет доступа к камере — разрешите в Настройках iOS"
        } else {
            sessionProblem = "Ошибка AR: \(error.localizedDescription)"
        }
        updateStatus()
    }

    func sessionWasInterrupted(_ session: ARSession) {
        silenceEverything()
        sessionProblem = "Камера приостановлена"
        updateStatus()
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        sessionProblem = nil
        updateStatus()
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool {
        // Lets the piano come back to the same spot on the table after an interruption.
        return true
    }

    // MARK: - Hand results → notes

    private func apply(_ result: HandFrameResult, displayTransform: CGAffineTransform) {
        guard placement == .placed else { return }

        // Keep the piano exactly on the real surface: follow the LiDAR-measured offset slowly.
        if let residual = result.surfaceResidual {
            surfaceBias += (residual - surfaceBias) * 0.03
            if abs(surfaceBias) > 0.002 {
                let step = surfaceBias * 0.08
                surface.nudgeHeight(by: step)
                surfaceBias -= step
            }
        }

        var observations: [FingerObservation] = []
        var effectiveHeights: [String: Float] = [:]
        var rawHeights: [String: Float] = [:]

        for finger in result.fingers {
            guard let height = finger.height, let u = finger.u, let v = finger.v else { continue }
            let effective = height - surfaceBias
            effectiveHeights[finger.id] = effective
            rawHeights[finger.id] = height

            // Fingertips land right at the edges of the keys as often as inside them:
            // a finger slightly off the keyboard plays the nearest key.
            if u >= -Self.edgeToleranceU, u <= 1.0 + Self.edgeToleranceU,
               v >= -Self.edgeToleranceV, v <= 1.0 + Self.edgeToleranceV {
                observations.append(FingerObservation(
                    id: finger.id,
                    u: min(1.0, max(0.0, u)),
                    v: min(1.0, max(0.0, v)),
                    height: effective,
                    timestamp: result.timestamp
                ))
            }
        }

        let events = tapDetector.update(observations: observations, timestamp: result.timestamp)
        handle(events)

        if isLogging {
            log(result, raw: rawHeights, effective: effectiveHeights, events: events)
        }

        guard showFingers else { return }
        let pressed = tapDetector.pressedFingerIds
        let nearLevel = tapDetector.releaseThreshold
        overlay.dots = result.fingers.map { finger in
            let screen = finger.imagePoint.applying(displayTransform)
            let effective = effectiveHeights[finger.id]

            let level: FingerDot.Level
            if pressed.contains(finger.id) {
                level = .pressed
            } else if let effective = effective {
                level = effective <= nearLevel ? .near : .hovering
            } else {
                level = .away
            }
            return FingerDot(
                id: finger.id,
                point: screen,
                level: level,
                heightMM: effective.map { Int(($0 * 1000.0).rounded()) }
            )
        }
    }

    /// Plays / stops notes for detector events.
    private func handle(_ events: [PianoTapEvent]) {
        for event in events {
            switch event.type {
            case .noteOn:
                audio.noteOn(midiNote: event.key.midiNote, frequency: event.key.frequency, velocity: event.velocity)
                surface.board?.setPressed(event.key.name, isPressed: true)
                advanceTrainer(played: event.key.name)
            case .noteOff:
                audio.noteOff(midiNote: event.key.midiNote)
                surface.board?.setPressed(event.key.name, isPressed: false)
            }
        }
    }

    /// Touches the published trainer only when the expected note was hit,
    /// so ordinary playing does not re-render the UI on every note.
    private func advanceTrainer(played noteName: String) {
        guard trainer.targetNote == noteName else { return }
        _ = trainer.onNotePlayed(noteName)
    }
}
