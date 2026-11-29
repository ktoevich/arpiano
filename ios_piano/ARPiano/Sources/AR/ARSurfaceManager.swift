import Foundation
import ARKit
import RealityKit
import Combine

/// Manages ARKit plane detection (desk surface) and anchors the 3D Piano.
public final class ARSurfaceManager: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var isSurfaceDetected: Bool = false
    @Published public var trackingStatus: String = "Detecting table surface..."
    
    public let arView: ARView
    public private(set) var pianoEntity: PianoEntity?
    public private(set) var tableAnchor: AnchorEntity?
    
    private var cancellables = Set<AnyCancellable>()
    
    public init(arView: ARView = ARView(frame: .zero)) {
        self.arView = arView
        super.init()
        setupARSession()
    }
    
    public func setupARSession() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal]
        configuration.environmentTexturing = .automatic
        
        // Use LiDAR scene reconstruction when available (iPhone Pro / iPad Pro)
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        
        arView.session.delegate = self
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }
    
    public func attachPiano(model: PianoKeyboardModel) {
        pianoEntity?.removeFromParent()
        tableAnchor?.removeFromParent()
        
        let newPiano = PianoEntity(model: model)
        self.pianoEntity = newPiano
        
        // Anchor to horizontal plane
        let anchor = AnchorEntity(plane: .horizontal, classification: .table, minimumBounds: [0.3, 0.3])
        anchor.addChild(newPiano)
        arView.scene.addAnchor(anchor)
        self.tableAnchor = anchor
    }
    
    public func repositionPianoAtCenter() {
        // Raycast from screen center to horizontal plane
        let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        guard let result = arView.raycast(from: center, allowing: .estimatedPlane, alignment: .horizontal).first,
              let piano = pianoEntity else { return }
        
        tableAnchor?.removeFromParent()
        let newAnchor = AnchorEntity(world: result.worldTransform)
        newAnchor.addChild(piano)
        arView.scene.addAnchor(newAnchor)
        self.tableAnchor = newAnchor
        self.isSurfaceDetected = true
        self.trackingStatus = "Piano anchored on desk"
    }
    
    // MARK: - ARSessionDelegate
    
    public func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for anchor in anchors {
            if let planeAnchor = anchor as? ARPlaneAnchor, planeAnchor.alignment == .horizontal {
                DispatchQueue.main.async {
                    if !self.isSurfaceDetected {
                        self.isSurfaceDetected = true
                        self.trackingStatus = "Surface found! Tap desk to place."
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
