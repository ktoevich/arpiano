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
    /// Height above the calibrated touch level, millimetres.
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

    static var restHeights: [String: Float] {
        guard let stored = defaults.dictionary(forKey: "restHeights") as? [String: Double] else { return [:] }
        return stored.mapValues { Float($0) }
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
    @Published private(set) var calibrationText: String?
    @Published private(set) var isCalibrated: Bool = false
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

    /// How close (mm above the resting level) a finger must come to count as a touch.
    @Published var touchThresholdMM: Float = Store.float("touchThresholdMM", 8.0) {
        didSet {
            Store.defaults.set(touchThresholdMM, forKey: "touchThresholdMM")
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
    /// Per-finger height (m) of the finger's upper side while it rests on the surface.
    private var restHeights: [String: Float] = Store.restHeights
    private static let defaultFingerRest: Float = 0.011
    private static let defaultThumbRest: Float = 0.016

    private var trackingProblem: String? = "Запуск камеры…"
    private var sessionProblem: String?

    private var calibrationRun = 0
    private var isCollectingCalibration = false
    private var calibrationSamples: [String: [Float]] = [:]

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
            contactThreshold: Store.float("touchThresholdMM", 8.0) / 1000.0,
            hysteresis: 0.007
        )
        super.init()

        isCalibrated = !restHeights.isEmpty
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
        cancelCalibration()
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
        cancelCalibration()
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

    // MARK: - Touch calibration

    /// Measures how high each finger reads while it simply rests on the table,
    /// so "touching" is judged relative to that instead of a guessed thickness.
    func startCalibration() {
        guard placement == .placed, surface.supportsSceneDepth else { return }
        calibrationRun += 1
        let run = calibrationRun
        isCollectingCalibration = false
        calibrationSamples.removeAll()
        handle(tapDetector.releaseAll())

        let steps: [(delay: Double, text: String)] = [
            (0.0, "Положите пальцы обеих рук на клавиши… 3"),
            (1.0, "Положите пальцы обеих рук на клавиши… 2"),
            (2.0, "Положите пальцы обеих рук на клавиши… 1"),
            (3.0, "Не двигайтесь — измеряю…")
        ]
        for step in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + step.delay) { [weak self] in
                guard let self = self, self.calibrationRun == run else { return }
                self.calibrationText = step.text
                if step.delay >= 3.0 {
                    self.isCollectingCalibration = true
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
            guard let self = self, self.calibrationRun == run else { return }
            self.finishCalibration(run: run)
        }
    }

    private func finishCalibration(run: Int) {
        isCollectingCalibration = false

        var measured = 0
        for (id, samples) in calibrationSamples where samples.count >= 10 {
            let sorted = samples.sorted()
            let median = sorted[sorted.count / 2]
            restHeights[id] = max(0.0, min(0.04, median))
            measured += 1
        }
        calibrationSamples.removeAll()

        if measured > 0 {
            Store.defaults.set(restHeights.mapValues { Double($0) }, forKey: "restHeights")
            isCalibrated = true
            calibrationText = "Готово: откалибровано пальцев — \(measured)"
        } else {
            calibrationText = "Пальцы не найдены. Держите руки на клавишах в кадре."
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, self.calibrationRun == run else { return }
            self.calibrationText = nil
        }
    }

    func resetCalibration() {
        cancelCalibration()
        restHeights.removeAll()
        Store.defaults.removeObject(forKey: "restHeights")
        isCalibrated = false
    }

    private func cancelCalibration() {
        calibrationRun += 1
        isCollectingCalibration = false
        calibrationSamples.removeAll()
        calibrationText = nil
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
                + "calibrated_fingers=\(restHeights.count) width_cm=\(widthCm)",
            "t,finger,u,v,raw_mm,height_mm,level_mm,pressed,surface_bias_mm,event"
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
            let level = tapDetector.touchLevel(for: finger.id) ?? 0.0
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
            surfaceBias += (residual - surfaceBias) * 0.15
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
            let aboveSurface = height - surfaceBias

            if isCollectingCalibration, u >= 0.0, u <= 1.0, v >= -0.1, v <= 1.1 {
                calibrationSamples[finger.id, default: []].append(aboveSurface)
            }

            let rest = restHeights[finger.id]
                ?? (finger.isThumb ? Self.defaultThumbRest : Self.defaultFingerRest)
            let effective = aboveSurface - rest
            effectiveHeights[finger.id] = effective
            rawHeights[finger.id] = aboveSurface

            if u >= 0.0, u <= 1.0, v >= 0.0, v <= 1.0 {
                observations.append(FingerObservation(
                    id: finger.id, u: u, v: v, height: effective, timestamp: result.timestamp
                ))
            }
        }

        // No notes while the user is holding still for calibration.
        let events = calibrationText != nil
            ? tapDetector.releaseAll()
            : tapDetector.update(observations: observations, timestamp: result.timestamp)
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
