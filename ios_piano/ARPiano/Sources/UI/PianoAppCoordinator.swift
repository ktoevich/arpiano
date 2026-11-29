import Foundation
import Combine
import CoreGraphics
import ARKit
import RealityKit

/// Central App Coordinator connecting ARKit, Vision Hand Tracking, Tap Detector, and AudioEngine.
public final class PianoAppCoordinator: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var numOctaves: Int = 2
    @Published public var trackedFingertips: [TrackedFingertip] = []
    
    public let audio = AudioEngine()
    public let surfaceManager = ARSurfaceManager()
    public let handTracker = VisionHandPoseTracker()
    public let trainer = MelodyTrainerModel()
    
    public private(set) var keyboardModel: PianoKeyboardModel
    public private(set) var tapDetector: TapDetector
    
    private var isProcessingFrame = false
    private let processingQueue = DispatchQueue(label: "com.arpiano.visionQueue", qos: .userInteractive)
    
    public override init() {
        let initialModel = PianoKeyboardModel(startOctave: 4, numOctaves: 2)
        self.keyboardModel = initialModel
        self.tapDetector = TapDetector(keyboard: initialModel, sensitivity: 0.65)
        super.init()
        
        surfaceManager.attachPiano(model: keyboardModel)
        surfaceManager.arView.session.delegate = self
    }
    
    public func rebuildKeyboard(octaves: Int) {
        self.numOctaves = octaves
        self.keyboardModel = PianoKeyboardModel(startOctave: 4, numOctaves: octaves)
        self.tapDetector = TapDetector(keyboard: keyboardModel, sensitivity: tapDetector.sensitivity)
        self.surfaceManager.attachPiano(model: keyboardModel)
        updateGuideHighlight()
    }
    
    public func handleScreenTap(at point: CGPoint) {
        // Direct touch on 3D RealityKit Entity as fallback/preview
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
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.audio.noteOff(midiNote: key.midiNote)
                piano.setKeyPressed(noteName, isPressed: false)
            }
        } else {
            surfaceManager.repositionPianoAtCenter()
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
                self.processFingertipsInARSpace(tips: tips, timestamp: timestamp)
            }
        }
    }
    
    private func processFingertipsInARSpace(tips: [TrackedFingertip], timestamp: TimeInterval) {
        guard let pianoEntity = surfaceManager.pianoEntity else { return }
        
        var normalizedFingers: [(id: String, u: Float, v: Float, timestamp: TimeInterval)] = []
        let arView = surfaceManager.arView
        
        for tip in tips {
            let screenPoint = CGPoint(
                x: tip.normalizedPoint.x * arView.bounds.width,
                y: tip.normalizedPoint.y * arView.bounds.height
            )
            
            // Raycast fingertip screen ray onto 3D piano plane
            if let result = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .horizontal).first {
                let worldPos = SIMD3<Float>(result.worldTransform.columns.3.x, result.worldTransform.columns.3.y, result.worldTransform.columns.3.z)
                let localPos = pianoEntity.convert(position: worldPos, from: nil)
                
                // Map local coordinates (-width/2 .. width/2, -depth/2 .. depth/2) to UV [0, 1]
                let u = (localPos.x / pianoEntity.physicalWidth) + 0.5
                let v = (localPos.z / pianoEntity.physicalDepth) + 0.5
                
                if u >= 0.0 && u <= 1.0 && v >= 0.0 && v <= 1.0 {
                    normalizedFingers.append((id: tip.id, u: u, v: v, timestamp: timestamp))
                }
            }
        }
        
        // 2. Feed into Hit & Tap Detector
        let events = tapDetector.update(fingersUV: normalizedFingers)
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
