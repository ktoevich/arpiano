import Foundation
import ARKit
import RealityKit
import Combine

/// Manages ARKit plane detection (desk surface) and anchors the 3D Piano.
public final class ARSurfaceManager: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var isSurfaceDetected: Bool = false
    @Published public var trackingStatus: String = "Tap desk or 'Anchor Piano' to place"
    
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
        
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }
    
    public func attachPiano(model: PianoKeyboardModel, physicalWidth: Float? = nil) {
        let currentWidth = physicalWidth ?? pianoEntity?.physicalWidth ?? model.preset.defaultWidth
        pianoEntity?.removeFromParent()
        tableAnchor?.removeFromParent()
        
        let newPiano = PianoEntity(model: model, physicalWidth: currentWidth)
        self.pianoEntity = newPiano
        
        // Spawn keyboard in front of camera by default (~40cm ahead, tilted flat on table level)
        // so user IMMEDIATELY sees it even before ARKit finishes scanning planes!
        let anchor = AnchorEntity(world: SIMD3<Float>(0.0, -0.15, -0.45))
        anchor.addChild(newPiano)
        arView.scene.addAnchor(anchor)
        self.tableAnchor = anchor
        self.trackingStatus = "Piano ready! Tap table to anchor or drag."
    }
    
    public func placePianoAtScreenPoint(_ screenPoint: CGPoint) {
        guard let piano = pianoEntity else { return }
        
        // 1. First attempt: raycast against detected physical table surface
        if let result = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .horizontal).first {
            tableAnchor?.removeFromParent()
            let newAnchor = AnchorEntity(world: result.worldTransform)
            newAnchor.addChild(piano)
            arView.scene.addAnchor(newAnchor)
            self.tableAnchor = newAnchor
            self.isSurfaceDetected = true
            self.trackingStatus = "Piano anchored on desk"
            return
        }
        
        // 2. Fallback: place 40cm along camera forward ray at desk height
        if let cameraTransform = arView.session.currentFrame?.camera.transform {
            var translation = matrix_identity_float4x4
            translation.columns.3.z = -0.45 // 45cm forward
            translation.columns.3.y = -0.15 // slightly downward
            let worldMatrix = matrix_multiply(cameraTransform, translation)
            
            tableAnchor?.removeFromParent()
            let newAnchor = AnchorEntity(world: worldMatrix)
            newAnchor.addChild(piano)
            arView.scene.addAnchor(newAnchor)
            self.tableAnchor = newAnchor
            self.isSurfaceDetected = true
            self.trackingStatus = "Piano placed in front of camera"
        }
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
    
    public func shiftPiano(deltaX: Float, deltaZ: Float) {
        guard let anchor = tableAnchor else { return }
        anchor.position.x += deltaX
        anchor.position.z += deltaZ
    }
    
    public func adjustHeight(deltaY: Float) {
        guard let anchor = tableAnchor else { return }
        anchor.position.y += deltaY
    }
    
    // MARK: - Plane Auto-Detection Callback
    
    public func handlePlaneDetected(at transform: simd_float4x4) {
        // If piano is still at floating default, anchor it gently to the newly found surface
        if !isSurfaceDetected, let piano = pianoEntity {
            tableAnchor?.removeFromParent()
            let newAnchor = AnchorEntity(world: transform)
            newAnchor.addChild(piano)
            arView.scene.addAnchor(newAnchor)
            self.tableAnchor = newAnchor
            self.isSurfaceDetected = true
            self.trackingStatus = "Surface found! Piano snapped to table."
        }
    }
}
