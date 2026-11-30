import Foundation
import ARKit
import RealityKit
import Combine

/// Manages ARKit plane detection (desk surface), LiDAR raycasting, and anchors the 3D Piano.
public final class ARSurfaceManager: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var isSurfaceDetected: Bool = false
    @Published public var trackingStatus: String = "Tap desk to place piano"
    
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
        
        // 1. Enable LiDAR Scene Reconstruction (Mesh + Depth) for iPhone Pro / iPad Pro
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        
        arView.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }
    
    public func attachPiano(model: PianoKeyboardModel, physicalWidth: Float? = nil) {
        let currentWidth = physicalWidth ?? pianoEntity?.physicalWidth ?? model.preset.defaultWidth
        pianoEntity?.removeFromParent()
        tableAnchor?.removeFromParent()
        
        let newPiano = PianoEntity(model: model, physicalWidth: currentWidth)
        self.pianoEntity = newPiano
        
        // Spawn keyboard anchored to horizontal plane (table/desk)
        let anchor = AnchorEntity(.plane(.horizontal, classification: .any, minimumBounds: [0.2, 0.2]))
        anchor.addChild(newPiano)
        arView.scene.addAnchor(anchor)
        self.tableAnchor = anchor
        self.trackingStatus = "Aim camera at desk or tap desk to anchor"
    }
    
    /// Positions the piano at the specified screen point using LiDAR mesh raycast, plane raycast, or camera unprojection.
    public func placePianoAtScreenPoint(_ screenPoint: CGPoint) {
        guard let piano = pianoEntity else { return }
        
        // 1. Direct raycast using ARKit: existing plane geometry, estimated plane, or infinite plane
        let raycastQueryTypes: [ARRaycastQuery.Target] = [
            .existingPlaneGeometry,
            .estimatedPlane,
            .existingPlaneInfinite
        ]
        
        for targetType in raycastQueryTypes {
            if let result = arView.raycast(from: screenPoint, allowing: targetType, alignment: .horizontal).first {
                applyTransform(result.worldTransform, to: piano)
                self.isSurfaceDetected = true
                self.trackingStatus = "Piano anchored to desk"
                return
            }
        }
        
        // 2. Direct ARKit unproject onto current desk plane
        if let currentAnchor = tableAnchor {
            let deskTransform = currentAnchor.transformMatrix(relativeTo: nil)
            if let hitWorldPos = arView.unproject(screenPoint, ontoPlane: deskTransform) {
                var newTransform = deskTransform
                newTransform.columns.3.x = hitWorldPos.x
                newTransform.columns.3.y = hitWorldPos.y
                newTransform.columns.3.z = hitWorldPos.z
                applyTransform(newTransform, to: piano)
                self.trackingStatus = "Piano moved on table"
                return
            }
        }
        
        // 3. LiDAR Depth map sampling if available (iPhone Pro)
        if let frame = arView.session.currentFrame,
           let depthData = frame.sceneDepth ?? frame.smoothedSceneDepth {
            let depthMap = depthData.depthMap
            let depthWidth = CVPixelBufferGetWidth(depthMap)
            let depthHeight = CVPixelBufferGetHeight(depthMap)
            
            // Map screen point to depth buffer coordinate
            let normX = max(0.0, min(1.0, screenPoint.x / arView.bounds.width))
            let normY = max(0.0, min(1.0, screenPoint.y / arView.bounds.height))
            let pixelX = Int(normX * CGFloat(depthWidth))
            let pixelY = Int(normY * CGFloat(depthHeight))
            
            CVPixelBufferLockBaseAddress(depthMap, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(depthMap) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
                let row = base.advanced(by: pixelY * bytesPerRow)
                let distance = row.assumingMemoryBound(to: Float32.self)[pixelX]
                CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
                
                if distance > 0.15 && distance < 3.0 {
                    // Project distance forward from camera transform
                    let cameraTransform = frame.camera.transform
                    var translation = matrix_identity_float4x4
                    translation.columns.3.z = -distance
                    let worldPos = matrix_multiply(cameraTransform, translation)
                    applyTransform(worldPos, to: piano)
                    self.isSurfaceDetected = true
                    self.trackingStatus = "Anchored with LiDAR (\(String(format: "%.2fm", distance)))"
                    return
                }
            } else {
                CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
            }
        }
        
        // 4. Fallback: Ray from camera forward (~50cm ahead, slightly down)
        if let cameraTransform = arView.session.currentFrame?.camera.transform {
            var translation = matrix_identity_float4x4
            translation.columns.3.z = -0.50
            translation.columns.3.y = -0.15
            let worldMatrix = matrix_multiply(cameraTransform, translation)
            applyTransform(worldMatrix, to: piano)
            self.trackingStatus = "Piano placed in front"
        }
    }
    
    private func applyTransform(_ transform: simd_float4x4, to piano: PianoEntity) {
        tableAnchor?.removeFromParent()
        
        // Ensure the piano lies horizontally on the desk surface (facing upward: Y is up [0, 1, 0])
        var flatTransform = transform
        flatTransform.columns.1 = simd_float4(0, 1, 0, 0) // Normal points vertically UP
        flatTransform.columns.0 = normalize(simd_float4(flatTransform.columns.0.x, 0, flatTransform.columns.0.z, 0)) // Horizontal X
        flatTransform.columns.2 = simd_float4(simd_cross(simd_float3(flatTransform.columns.0.x, flatTransform.columns.0.y, flatTransform.columns.0.z), simd_float3(0, 1, 0)), 0) // Z = X cross Y
        
        let newAnchor = AnchorEntity(world: flatTransform)
        newAnchor.addChild(piano)
        arView.scene.addAnchor(newAnchor)
        self.tableAnchor = newAnchor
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
    
    public func handlePlaneDetected(at transform: simd_float4x4) {
        // If not anchored to table yet, gently snap
        if !isSurfaceDetected, let piano = pianoEntity {
            applyTransform(transform, to: piano)
            self.isSurfaceDetected = true
            self.trackingStatus = "Snapped to detected table"
        }
    }
}
