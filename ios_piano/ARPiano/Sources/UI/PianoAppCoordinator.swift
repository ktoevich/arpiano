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
    
    private var isProcessingFrame = false
    private let processingQueue = DispatchQueue(label: "com.arpiano.visionQueue", qos: .userInteractive)
    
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
        // If in placement mode, tap moves the entire piano to that desk point
        if isAdjustingPlacement {
            surfaceManager.placePianoAtScreenPoint(point)
            isAdjustingPlacement = false
            return
        }
        
        // Direct tap on 3D piano keys as preview / touch fallback
        guard let piano = surfaceManager.pianoEntity else {
            surfaceManager.repositionPianoAtCenter()
            return
        }
        
        if let hitEntity = surfaceManager.arView.entity(at: point) as? ModelEntity,
           let noteName = hitEntity.name as String?,
           let key = keyboardModel.keysByName[noteName] {
            audio.noteOn(midiNote: key.midiNote, frequency: key.frequency, velocity: 0.85)
            piano.setKeyPressed(noteName, isPressed: true)
            _ = trainer.onNotePlayed(noteName)
            updateGuideHighlight()
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                self.audio.noteOff(midiNote: key.midiNote)
                piano.setKeyPressed(noteName, isPressed: false)
            }
        } else {
            // Tap outside keys re-anchors to desk
            surfaceManager.placePianoAtScreenPoint(point)
        }
    }
    
    public func updateGuideHighlight() {
        surfaceManager.pianoEntity?.highlightGuideKey(trainer.targetNote)
    }
    
    // MARK: - ARSessionDelegate Vision Pipeline
    
    public func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !isProcessingFrame else { return }
        isProcessingFrame = true
        
        let pixelBuffer = frame.capturedImage
        let timestamp = frame.timestamp
        
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            defer { self.isProcessingFrame = false }
            
            // 1. Run Vision Hand Pose Tracking on frame
            let tips = self.handTracker.processFrame(pixelBuffer: pixelBuffer, timestamp: timestamp)
            
            DispatchQueue.main.async {
                self.trackedFingertips = tips
                self.processFingertips3D(tips: tips, frame: frame, timestamp: timestamp)
            }
        }
    }
    
    private func processFingertips3D(tips: [TrackedFingertip], frame: ARFrame, timestamp: TimeInterval) {
        guard let pianoEntity = surfaceManager.pianoEntity,
              let tableAnchor = surfaceManager.tableAnchor else { return }
        
        var observations: [Finger3DObservation] = []
        let arView = surfaceManager.arView
        
        // Desk plane world normal and position
        let deskWorldTransform = tableAnchor.transformMatrix(relativeTo: nil)
        let deskPlanePos = SIMD3<Float>(deskWorldTransform.columns.3.x, deskWorldTransform.columns.3.y, deskWorldTransform.columns.3.z)
        let deskNormal = normalize(SIMD3<Float>(deskWorldTransform.columns.1.x, deskWorldTransform.columns.1.y, deskWorldTransform.columns.1.z))
        
        for tip in tips {
            let screenPoint = CGPoint(
                x: tip.normalizedPoint.x * arView.bounds.width,
                y: tip.normalizedPoint.y * arView.bounds.height
            )
            
            // Raycast onto horizontal surface
            if let result = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .horizontal).first {
                let hitWorldPos = SIMD3<Float>(result.worldTransform.columns.3.x, result.worldTransform.columns.3.y, result.worldTransform.columns.3.z)
                
                // Map to piano local coordinates
                let localPos = pianoEntity.convert(position: hitWorldPos, from: nil)
                let u = (localPos.x / pianoEntity.physicalWidth) + 0.5
                let v = (localPos.z / pianoEntity.physicalDepth) + 0.5
                
                // Height above desk surface (dot product with desk normal)
                let heightAboveDesk = dot(hitWorldPos - deskPlanePos, deskNormal)
                
                if u >= -0.05 && u <= 1.05 && v >= -0.05 && v <= 1.05 {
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
        
        // 2. Feed into 3D Height + Velocity Tap Detector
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
