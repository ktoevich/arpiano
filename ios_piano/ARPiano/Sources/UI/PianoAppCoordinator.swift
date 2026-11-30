import Foundation
import Combine
import CoreGraphics
import ARKit
import RealityKit

/// Central App Coordinator connecting ARKit, Vision Hand Tracking, Tap Detector, and AudioEngine.
public final class PianoAppCoordinator: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var currentPreset: KeyboardLayoutPreset = .keys49
    @Published public var keyboardScaleCm: Float = 68.0 // Width in centimeters
    @Published public var trackedFingertips: [TrackedFingertip] = []
    @Published public var isAdjustingPlacement: Bool = false
    
    public var audio = AudioEngine()
    public var surfaceManager = ARSurfaceManager()
    public var handTracker = VisionHandPoseTracker()
    public var trainer = MelodyTrainerModel()
    
    public var keyboardModel: PianoKeyboardModel
    public var tapDetector: TapDetector
    
    // Background frame processing without stalling UI
    private var isProcessingFrame = false
    private let processingQueue = DispatchQueue(label: "com.arpiano.visionQueue", qos: .userInteractive)
    private var frameCounter: Int = 0
    
    public override init() {
        let initialModel = PianoKeyboardModel(preset: .keys49)
        self.keyboardModel = initialModel
        self.tapDetector = TapDetector(keyboard: initialModel, sensitivity: 0.65)
        super.init()
        
        surfaceManager.attachPiano(model: keyboardModel, physicalWidth: 0.68)
        surfaceManager.arView.session.delegate = self
    }
    
    public func changePreset(_ preset: KeyboardLayoutPreset) {
        self.currentPreset = preset
        self.keyboardScaleCm = preset.defaultWidth * 100.0
        self.keyboardModel = PianoKeyboardModel(preset: preset)
        self.tapDetector = TapDetector(keyboard: keyboardModel, sensitivity: tapDetector.sensitivity)
        self.surfaceManager.attachPiano(model: keyboardModel, physicalWidth: preset.defaultWidth)
        updateGuideHighlight()
    }
    
    public func setKeyboardWidthMeters(_ widthMeters: Float) {
        self.keyboardScaleCm = widthMeters * 100.0
        surfaceManager.pianoEntity?.updateScale(newWidth: widthMeters)
    }
    
    public func handleScreenTap(at point: CGPoint) {
        // If in placement mode, move the piano to that tapped desk spot
        if isAdjustingPlacement {
            surfaceManager.placePianoAtScreenPoint(point)
            isAdjustingPlacement = false
            return
        }
        
        guard let piano = surfaceManager.pianoEntity else {
            surfaceManager.repositionPianoAtCenter()
            return
        }
        
        // 1. Direct hit-test against virtual 3D piano keys (with CollisionComponent)
        let hitResults = surfaceManager.arView.hitTest(point, query: .nearest, mask: .all)
        if let firstHit = hitResults.first {
            let hitEntity = firstHit.entity
            let noteName = hitEntity.name
            if let key = keyboardModel.keysByName[noteName] {
                triggerKeyPlay(key: key, piano: piano)
                return
            }
        }
        
        // 2. Direct check on arView.entity(at:) fallback
        if let hitEntity = surfaceManager.arView.entity(at: point) as? ModelEntity,
           let key = keyboardModel.keysByName[hitEntity.name] {
            triggerKeyPlay(key: key, piano: piano)
            return
        }
        
        // 3. Mathematical projected hit-test on keyboard plane:
        // Converts screen tap point into keyboard local space [0, 1] (u, v)
        if let anchor = surfaceManager.tableAnchor {
            let deskTransform = anchor.transformMatrix(relativeTo: nil)
            if let hitWorldPos = surfaceManager.arView.unproject(point, ontoPlane: deskTransform) {
                let localPos = piano.convert(position: hitWorldPos, from: nil)
                let u = (localPos.x / piano.physicalWidth) + 0.5
                let v = (localPos.z / piano.physicalDepth) + 0.5
                
                if let key = keyboardModel.keyAt(u: u, v: v) {
                    triggerKeyPlay(key: key, piano: piano)
                    return
                }
            }
        }
        
        // 4. Tap outside keys moves / re-anchors piano to tapped desk point
        surfaceManager.placePianoAtScreenPoint(point)
    }
    
    private func triggerKeyPlay(key: PianoKey, piano: PianoEntity) {
        audio.noteOn(midiNote: key.midiNote, frequency: key.frequency, velocity: 0.85)
        piano.setKeyPressed(key.name, isPressed: true)
        _ = trainer.onNotePlayed(key.name)
        updateGuideHighlight()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            self.audio.noteOff(midiNote: key.midiNote)
            piano.setKeyPressed(key.name, isPressed: false)
        }
    }
    
    public func updateGuideHighlight() {
        surfaceManager.pianoEntity?.highlightGuideKey(trainer.targetNote)
    }
    
    // MARK: - ARSessionDelegate
    
    public func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for anchor in anchors {
            if let planeAnchor = anchor as? ARPlaneAnchor, planeAnchor.alignment == .horizontal {
                DispatchQueue.main.async {
                    self.surfaceManager.handlePlaneDetected(at: planeAnchor.transform)
                }
            }
        }
    }
    
    public func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        DispatchQueue.main.async {
            switch camera.trackingState {
            case .normal:
                self.surfaceManager.trackingStatus = self.surfaceManager.isSurfaceDetected ? "Ready" : "Move iPhone slowly over desk..."
            case .limited(let reason):
                switch reason {
                case .initializing:
                    self.surfaceManager.trackingStatus = "Initializing AR..."
                case .excessiveMotion:
                    self.surfaceManager.trackingStatus = "Too fast! Slow down."
                case .insufficientFeatures:
                    self.surfaceManager.trackingStatus = "Point camera at a textured surface/desk."
                case .relocalizing:
                    self.surfaceManager.trackingStatus = "Relocalizing..."
                @unknown default:
                    self.surfaceManager.trackingStatus = "Tracking limited."
                }
            case .notAvailable:
                self.surfaceManager.trackingStatus = "AR not available."
            }
        }
    }
    
    public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        // Process every 2nd frame if needed to maintain smooth 60 FPS UI without thermal throttle
        frameCounter += 1
        if frameCounter % 2 != 0 && isProcessingFrame {
            return
        }
        
        guard !isProcessingFrame else { return }
        isProcessingFrame = true
        
        let viewBounds = surfaceManager.arView.bounds
        let timestamp = frame.timestamp
        
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.isProcessingFrame = false }
            
            let tips = self.handTracker.processFrame(
                frame: frame,
                viewBounds: viewBounds
            )
            
            DispatchQueue.main.async {
                self.trackedFingertips = tips
                self.processFingertips3D(tips: tips, timestamp: timestamp)
            }
        }
    }
    
    private func processFingertips3D(tips: [TrackedFingertip], timestamp: TimeInterval) {
        guard let pianoEntity = surfaceManager.pianoEntity,
              let tableAnchor = surfaceManager.tableAnchor else { return }
        
        var observations: [Finger3DObservation] = []
        let arView = surfaceManager.arView
        
        let deskWorldTransform = tableAnchor.transformMatrix(relativeTo: nil)
        let deskPlanePos = SIMD3<Float>(deskWorldTransform.columns.3.x, deskWorldTransform.columns.3.y, deskWorldTransform.columns.3.z)
        let deskNormal = normalize(SIMD3<Float>(deskWorldTransform.columns.1.x, deskWorldTransform.columns.1.y, deskWorldTransform.columns.1.z))
        
        for tip in tips {
            let screenPoint = CGPoint(
                x: tip.normalizedPoint.x * arView.bounds.width,
                y: tip.normalizedPoint.y * arView.bounds.height
            )
            
            // 1. Raycast using LiDAR mesh, physical plane, or unprojection
            var targetWorldPos: SIMD3<Float>?
            
            // Project screen point onto desk plane
            if let unprojected = arView.unproject(screenPoint, ontoPlane: deskWorldTransform) {
                targetWorldPos = unprojected
            } else if let rayHit = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .horizontal).first {
                targetWorldPos = SIMD3<Float>(rayHit.worldTransform.columns.3.x, rayHit.worldTransform.columns.3.y, rayHit.worldTransform.columns.3.z)
            } else if let rayHit = arView.raycast(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .horizontal).first {
                targetWorldPos = SIMD3<Float>(rayHit.worldTransform.columns.3.x, rayHit.worldTransform.columns.3.y, rayHit.worldTransform.columns.3.z)
            }
            
            if let worldPos = targetWorldPos {
                let localPos = pianoEntity.convert(position: worldPos, from: nil)
                let u = (localPos.x / pianoEntity.physicalWidth) + 0.5
                let v = (localPos.z / pianoEntity.physicalDepth) + 0.5
                
                // Height in meters above desk surface (distance along normal)
                let heightAboveDesk = abs(dot(worldPos - deskPlanePos, deskNormal))
                
                // Check if finger is roughly within keyboard area
                if u >= -0.08 && u <= 1.08 && v >= -0.08 && v <= 1.08 {
                    let clampedU = max(0.0, min(1.0, u))
                    let clampedV = max(0.0, min(1.0, v))
                    observations.append(Finger3DObservation(
                        id: tip.id,
                        u: clampedU,
                        v: clampedV,
                        heightAboveDesk: heightAboveDesk,
                        timestamp: timestamp
                    ))
                }
            }
        }
        
        // Feed into 3D Height + Velocity Tap Detector
        let events = tapDetector.update(observations: observations)
        for event in events {
            switch event.type {
            case .noteOn:
                audio.noteOn(midiNote: event.key.midiNote, frequency: event.key.frequency, velocity: event.velocity)
                pianoEntity.setKeyPressed(event.key.name, isPressed: true)
                if trainer.onNotePlayed(event.key.name) {
                    updateGuideHighlight()
                }
            case .noteOff:
                audio.noteOff(midiNote: event.key.midiNote)
                pianoEntity.setKeyPressed(event.key.name, isPressed: false)
            }
        }
    }
}
