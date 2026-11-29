import Foundation
import ARKit
import RealityKit
import Combine

/// Manages ARKit plane detection (desk surface) and anchors the 3D Piano.
public final class ARSurfaceManager: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var isSurfaceDetected: Bool = false
    @Published public var trackingStatus: String = "Point camera at your desk..."
    
    public let arView: ARView
    public private(set) var pianoEntity: PianoEntity?
    public private(set) var tableAnchor: AnchorEntity?
    
    public override init() {
        self.arView = ARView(frame: .zero)
        super.init()
        setupARSession()
    }
    
    public func setupARSession() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        configuration.environmentTexturing = .automatic
        
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        
        arView.session.delegate = self
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }
    
    public func attachPiano(model: PianoKeyboardModel, physicalWidth: Float? = nil) {
        let currentWidth = physicalWidth ?? pianoEntity?.physicalWidth ?? model.preset.defaultWidth
        pianoEntity?.removeFromParent()
        tableAnchor?.removeFromParent()
        
        let newPiano = PianoEntity(model: model, physicalWidth: currentWidth)
        self.pianoEntity = newPiano
        
        let anchor = AnchorEntity(plane: .horizontal, classification: .table, minimumBounds: [0.3, 0.3])
        anchor.addChild(newPiano)
        arView.scene.addAnchor(anchor)
        self.tableAnchor = anchor
    }
    
    public func placePianoAtScreenPoint(_ screenPoint: CGPoint) {
        guard let result = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .horizontal).first,
              let piano = pianoEntity else { return }
        
        tableAnchor?.removeFromParent()
        let newAnchor = AnchorEntity(world: result.worldTransform)
        newAnchor.addChild(piano)
        arView.scene.addAnchor(newAnchor)
        self.tableAnchor = newAnchor
        self.isSurfaceDetected = true
        self.trackingStatus = "Piano anchored on desk"
    }
    
    public func repositionPianoAtCenter() {
        let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        placePianoAtScreenPoint(center)
    }
    
    public func rotatePiano(byDegrees deltaDegrees: Float) {
        guard let anchor = tableAnchor else { return }
        let radians = deltaDegrees * .pi / 180.0
        anchor.orientation *= simd_quatf(angle: radians, axis: [0, 1, 0])
    }
    
    // MARK: - ARSessionDelegate
    
    public func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for anchor in anchors {
            if let planeAnchor = anchor as? ARPlaneAnchor, planeAnchor.alignment == .horizontal {
                DispatchQueue.main.async {
                    if !self.isSurfaceDetected {
                        self.isSurfaceDetected = true
                        self.trackingStatus = "Surface found! Tap desk to place piano."
                    }
                }
            }
        }
    }
    
    public func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        DispatchQueue.main.async {
            switch camera.trackingState {
            case .normal:
                self.trackingStatus = self.isSurfaceDetected ? "Ready" : "Move iPhone slowly over desk..."
            case .limited(let reason):
                switch reason {
                case .initializing:
                    self.trackingStatus = "Initializing AR..."
                case .excessiveMotion:
                    self.trackingStatus = "Too fast! Slow down."
                case .insufficientFeatures:
                    self.trackingStatus = "Point camera at a textured surface/desk."
                case .relocalizing:
                    self.trackingStatus = "Relocalizing..."
                @unknown default:
                    self.trackingStatus = "Tracking limited."
                }
            case .notAvailable:
                self.trackingStatus = "AR not available."
            }
        }
    }
}
