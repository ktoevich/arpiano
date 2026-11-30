import Foundation
import Combine
import CoreGraphics
import ARKit
import RealityKit
import UIKit

/// Central App Coordinator connecting ARKit, Vision Hand Tracking, Tap Detector, and AudioEngine.
public final class PianoAppCoordinator: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var currentPreset: KeyboardLayoutPreset = .keys49
    @Published public var keyboardScaleCm: Float = 68.0
    @Published public var trackedFingertips: [TrackedFingertip] = []
    @Published public var isMovingPiano: Bool = false   // true = pan gesture moves piano

    public var audio = AudioEngine()
    public var surfaceManager = ARSurfaceManager()
    public var handTracker = VisionHandPoseTracker()
    public var trainer = MelodyTrainerModel()

    public var keyboardModel: PianoKeyboardModel
    public var tapDetector: TapDetector

    // Frame processing throttle
    private var isProcessingFrame = false
    private let processingQueue = DispatchQueue(label: "com.arpiano.visionQueue", qos: .userInteractive)
    private var frameCounter: Int = 0

    public override init() {
        let model = PianoKeyboardModel(preset: .keys49)
        self.keyboardModel = model
        self.tapDetector = TapDetector(keyboard: model, sensitivity: 0.65)
        super.init()
        surfaceManager.attachPiano(model: model, physicalWidth: 0.68)
        surfaceManager.arView.session.delegate = self
    }

    // MARK: - Preset / Size

    public func changePreset(_ preset: KeyboardLayoutPreset) {
        self.currentPreset = preset
        self.keyboardScaleCm = preset.defaultWidth * 100.0
        let newModel = PianoKeyboardModel(preset: preset)
        self.keyboardModel = newModel
        self.tapDetector = TapDetector(keyboard: newModel, sensitivity: tapDetector.sensitivity)
        self.surfaceManager.attachPiano(model: newModel, physicalWidth: preset.defaultWidth)
        updateGuideHighlight()
    }

    public func setKeyboardWidthMeters(_ widthMeters: Float) {
        self.keyboardScaleCm = widthMeters * 100.0
        surfaceManager.pianoEntity?.updateScale(newWidth: widthMeters)
    }

    // MARK: - Touch

    public func handleScreenTap(at point: CGPoint) {
        guard let piano = surfaceManager.pianoEntity else {
            surfaceManager.repositionPianoAtCenter()
            return
        }

        // If in move mode, place piano and exit move mode
        if isMovingPiano {
            surfaceManager.placePianoAtScreenPoint(point)
            isMovingPiano = false
            return
        }

        // 1. RealityKit hit-test on 3D key entities (fastest, most accurate)
        let hits = surfaceManager.arView.hitTest(point, query: .nearest, mask: .all)
        for hit in hits {
            if let key = keyboardModel.keysByName[hit.entity.name] {
                triggerKeyPlay(key: key, piano: piano)
                return
            }
        }

        // 2. Fallback: entity(at:)
        if let entity = surfaceManager.arView.entity(at: point),
           let key = keyboardModel.keysByName[entity.name] {
            triggerKeyPlay(key: key, piano: piano)
            return
        }

        // 3. Mathematical projection onto desk plane
        if let anchor = surfaceManager.tableAnchor {
            let planeT = anchor.transformMatrix(relativeTo: nil)
            if let worldPos = surfaceManager.arView.unproject(point, ontoPlane: planeT) {
                let local = piano.convert(position: worldPos, from: nil)
                let u = (local.x / piano.physicalWidth) + 0.5
                let v = (local.z / piano.physicalDepth) + 0.5
                if let key = keyboardModel.keyAt(u: u, v: v) {
                    triggerKeyPlay(key: key, piano: piano)
                    return
                }
            }
        }

        // 4. Tap outside keys — reposition piano (also acts as "place here" on first tap)
        surfaceManager.placePianoAtScreenPoint(point)
    }

    public func handlePanDrag(at point: CGPoint, state: UIGestureRecognizer.State) {
        // Always allow panning to move piano when isMovingPiano, or on long hold
        guard isMovingPiano else { return }
        if state == .began || state == .changed {
            surfaceManager.placePianoAtScreenPoint(point)
        } else if state == .ended {
            isMovingPiano = false
        }
    }

    private func triggerKeyPlay(key: PianoKey, piano: PianoEntity) {
        audio.noteOn(midiNote: key.midiNote, frequency: key.frequency, velocity: 0.85)
        piano.setKeyPressed(key.name, isPressed: true)
        _ = trainer.onNotePlayed(key.name)
        updateGuideHighlight()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            self?.audio.noteOff(midiNote: key.midiNote)
            self?.surfaceManager.pianoEntity?.setKeyPressed(key.name, isPressed: false)
        }
    }

    // MARK: - Guide Highlight

    func updateGuideHighlight() {
        if trainer.isEnabled {
            surfaceManager.pianoEntity?.highlightGuideKey(trainer.targetNote)
        } else {
            surfaceManager.pianoEntity?.highlightGuideKey(nil)
        }
    }

    // MARK: - ARSessionDelegate

    public func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        DispatchQueue.main.async { [weak self] in
            switch camera.trackingState {
            case .normal:
                self?.surfaceManager.trackingStatus = "Tracking OK – tap the desk"
            case .limited(let reason):
                switch reason {
                case .initializing:
                    self?.surfaceManager.trackingStatus = "Initializing…"
                case .relocalizing:
                    self?.surfaceManager.trackingStatus = "Relocalizing…"
                case .insufficientFeatures:
                    self?.surfaceManager.trackingStatus = "Move camera over desk (needs texture)"
                case .excessiveMotion:
                    self?.surfaceManager.trackingStatus = "Move more slowly"
                @unknown default:
                    self?.surfaceManager.trackingStatus = "Limited tracking"
                }
            case .notAvailable:
                self?.surfaceManager.trackingStatus = "AR not available"
            }
        }
    }

    public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        frameCounter += 1
        guard !isProcessingFrame, frameCounter % 2 == 0 else { return }
        isProcessingFrame = true

        let viewBounds = surfaceManager.arView.bounds
        let timestamp = frame.timestamp

        // Capture current orientation on main thread before async
        let orientation = UIApplication.shared.windows.first?.windowScene?.interfaceOrientation ?? .portrait

        processingQueue.async { [weak self] in
            guard let self else { return }
            defer { self.isProcessingFrame = false }

            let tips = self.handTracker.processFrame(frame: frame, viewBounds: viewBounds, orientation: orientation)
            DispatchQueue.main.async {
                self.trackedFingertips = tips
                self.processFingertips3D(tips: tips, timestamp: timestamp)
            }
        }
    }

    // MARK: - Hand Tracking → Key Events

    private func processFingertips3D(tips: [TrackedFingertip], timestamp: TimeInterval) {
        guard let piano = surfaceManager.pianoEntity,
              let anchor = surfaceManager.tableAnchor else { return }

        let deskT = anchor.transformMatrix(relativeTo: nil)
        let deskPos = SIMD3<Float>(deskT.columns.3.x, deskT.columns.3.y, deskT.columns.3.z)
        let deskNormal = normalize(SIMD3<Float>(deskT.columns.1.x, deskT.columns.1.y, deskT.columns.1.z))
        let arView = surfaceManager.arView

        var observations: [Finger3DObservation] = []

        for tip in tips {
            let screenPt = CGPoint(
                x: tip.normalizedPoint.x * arView.bounds.width,
                y: tip.normalizedPoint.y * arView.bounds.height
            )

            var worldPos: SIMD3<Float>?

            // Try unproject onto desk plane first
            if let p = arView.unproject(screenPt, ontoPlane: deskT) {
                worldPos = p
            } else if let hit = arView.raycast(from: screenPt, allowing: .existingPlaneGeometry, alignment: .horizontal).first {
                worldPos = SIMD3<Float>(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
            } else if let hit = arView.raycast(from: screenPt, allowing: .estimatedPlane, alignment: .horizontal).first {
                worldPos = SIMD3<Float>(hit.worldTransform.columns.3.x, hit.worldTransform.columns.3.y, hit.worldTransform.columns.3.z)
            }

            guard let pos = worldPos else { continue }

            let local = piano.convert(position: pos, from: nil)
            let u = (local.x / piano.physicalWidth) + 0.5
            let v = (local.z / piano.physicalDepth) + 0.5
            let height = max(0, dot(pos - deskPos, deskNormal))

            // Extend keyboard area bounds slightly for edge keys
            if u >= -0.1 && u <= 1.1 && v >= -0.1 && v <= 1.1 {
                observations.append(Finger3DObservation(
                    id: tip.id,
                    u: max(0, min(1, u)),
                    v: max(0, min(1, v)),
                    heightAboveDesk: height,
                    timestamp: timestamp
                ))
            }
        }

        let events = tapDetector.update(observations: observations)
        for event in events {
            switch event.type {
            case .noteOn:
                audio.noteOn(midiNote: event.key.midiNote, frequency: event.key.frequency, velocity: event.velocity)
                piano.setKeyPressed(event.key.name, isPressed: true)
                if trainer.onNotePlayed(event.key.name) { updateGuideHighlight() }
            case .noteOff:
                audio.noteOff(midiNote: event.key.midiNote)
                piano.setKeyPressed(event.key.name, isPressed: false)
            }
        }
    }
}
