import Foundation
import ARKit
import RealityKit
import Combine

/// Manages ARKit plane detection (desk surface), LiDAR raycasting, and anchors the 3D Piano.
public final class ARSurfaceManager: NSObject, ObservableObject, ARSessionDelegate {
    @Published public var isSurfaceDetected: Bool = false
    @Published public var trackingStatus: String = "Move camera over your desk…"

    public let arView: ARView
    public private(set) var pianoEntity: PianoEntity?
    public private(set) var tableAnchor: AnchorEntity?

    // Best detected horizontal plane so far (world transform)
    private var bestPlaneTransform: simd_float4x4?

    public override init() {
        self.arView = ARView(frame: .zero)
        super.init()
        setupARSession()
    }

    public func setupARSession() {
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        config.environmentTexturing = .automatic

        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }

        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        arView.session.delegate = self
    }

    // MARK: - Attach / Build Piano

    public func attachPiano(model: PianoKeyboardModel, physicalWidth: Float? = nil) {
        let w = physicalWidth ?? pianoEntity?.physicalWidth ?? model.preset.defaultWidth
        pianoEntity?.removeFromParent()
        tableAnchor?.removeFromParent()

        let piano = PianoEntity(model: model, physicalWidth: w)
        self.pianoEntity = piano

        // Start with a world anchor 60cm in front of camera so user sees piano immediately
        let startTransform = cameraForwardTransform(distance: 0.60, downOffset: 0.20)
        let anchor = AnchorEntity(world: startTransform)
        anchor.addChild(piano)
        arView.scene.addAnchor(anchor)
        self.tableAnchor = anchor
        self.trackingStatus = "Piano ready – tap the desk to anchor it"
    }

    // MARK: - Placement

    /// Place piano at the tapped screen point using best available method.
    public func placePianoAtScreenPoint(_ screenPoint: CGPoint) {
        guard let piano = pianoEntity else { return }

        // 1. Raycast against existing detected plane geometry (most accurate)
        if let hit = arView.raycast(from: screenPoint, allowing: .existingPlaneGeometry, alignment: .horizontal).first {
            snapPiano(piano, to: hit.worldTransform)
            trackingStatus = "Piano anchored to desk ✓"
            isSurfaceDetected = true
            return
        }

        // 2. Estimated plane
        if let hit = arView.raycast(from: screenPoint, allowing: .estimatedPlane, alignment: .horizontal).first {
            snapPiano(piano, to: hit.worldTransform)
            trackingStatus = "Piano placed (estimated surface)"
            isSurfaceDetected = true
            return
        }

        // 3. If we already have a known table anchor, project onto its plane
        if let anchor = tableAnchor {
            let planeTransform = anchor.transformMatrix(relativeTo: nil)
            if let hit = arView.unproject(screenPoint, ontoPlane: planeTransform) {
                var t = planeTransform
                t.columns.3 = simd_float4(hit.x, hit.y, hit.z, 1)
                snapPiano(piano, to: t)
                trackingStatus = "Piano moved on desk"
                return
            }
        }

        // 4. Use bestPlaneTransform we stored from ARPlaneAnchor callbacks
        if let planeT = bestPlaneTransform {
            if let hit = arView.unproject(screenPoint, ontoPlane: planeT) {
                var t = planeT
                t.columns.3 = simd_float4(hit.x, hit.y, hit.z, 1)
                snapPiano(piano, to: t)
                trackingStatus = "Piano placed on detected surface"
                isSurfaceDetected = true
                return
            }
        }

        // 5. LiDAR depth fallback
        if let worldPos = lidarWorldPosition(for: screenPoint) {
            let t = flatHorizontalTransform(at: worldPos)
            snapPiano(piano, to: t)
            trackingStatus = "Piano placed via LiDAR depth"
            isSurfaceDetected = true
            return
        }

        // 6. Last resort: place 60cm in front of camera at table height
        let t = cameraForwardTransform(distance: 0.60, downOffset: 0.20)
        snapPiano(piano, to: t)
        trackingStatus = "Piano placed in front (scan your desk!)"
    }

    public func repositionPianoAtCenter() {
        let center = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        placePianoAtScreenPoint(center)
    }

    // MARK: - Rotation / Scale

    public func rotatePiano(byRadians delta: Float) {
        tableAnchor?.orientation *= simd_quatf(angle: delta, axis: [0, 1, 0])
    }

    // MARK: - ARSessionDelegate

    public func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for anchor in anchors.compactMap({ $0 as? ARPlaneAnchor }) where anchor.alignment == .horizontal {
            updateBestPlane(anchor)
            // Auto-snap piano on first horizontal plane detection
            if !isSurfaceDetected {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if !self.isSurfaceDetected, let piano = self.pianoEntity {
                        self.snapPiano(piano, to: anchor.transform)
                        self.isSurfaceDetected = true
                        self.trackingStatus = "Piano anchored to desk ✓"
                    }
                }
            }
        }
    }

    public func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        for anchor in anchors.compactMap({ $0 as? ARPlaneAnchor }) where anchor.alignment == .horizontal {
            updateBestPlane(anchor)
        }
    }

    // MARK: - Helpers

    private func updateBestPlane(_ anchor: ARPlaneAnchor) {
        // Prefer larger planes (more confident surface)
        let extent = anchor.planeExtent
        let area = extent.width * extent.height
        if let prev = bestPlaneTransform {
            let _ = prev // keep existing if bigger
        }
        // Always update — latest is most accurate
        bestPlaneTransform = anchor.transform
    }

    private func snapPiano(_ piano: PianoEntity, to worldTransform: simd_float4x4) {
        tableAnchor?.removeFromParent()

        // Force-horizontal: Y axis up, X/Z lie on the desk plane
        var flat = worldTransform
        flat.columns.1 = simd_float4(0, 1, 0, 0)
        let xRaw = simd_float3(worldTransform.columns.0.x, 0, worldTransform.columns.0.z)
        let xLen = simd_length(xRaw)
        flat.columns.0 = xLen > 1e-5
            ? simd_float4(xRaw / xLen, 0)
            : simd_float4(1, 0, 0, 0)
        let xAxis = simd_float3(flat.columns.0.x, flat.columns.0.y, flat.columns.0.z)
        let zAxis = simd_cross(simd_float3(0, 1, 0), xAxis)
        flat.columns.2 = simd_float4(zAxis.x, zAxis.y, zAxis.z, 0)

        let newAnchor = AnchorEntity(world: flat)
        newAnchor.addChild(piano)
        arView.scene.addAnchor(newAnchor)
        self.tableAnchor = newAnchor
    }

    private func cameraForwardTransform(distance: Float, downOffset: Float) -> simd_float4x4 {
        guard let frame = arView.session.currentFrame else { return matrix_identity_float4x4 }
        var t = matrix_identity_float4x4
        t.columns.3.z = -distance
        t.columns.3.y = -downOffset
        let world = matrix_multiply(frame.camera.transform, t)
        return flatHorizontalTransform(at: simd_float3(world.columns.3.x, world.columns.3.y, world.columns.3.z))
    }

    private func flatHorizontalTransform(at position: SIMD3<Float>) -> simd_float4x4 {
        var t = matrix_identity_float4x4
        t.columns.3 = simd_float4(position.x, position.y, position.z, 1)
        return t
    }

    private func lidarWorldPosition(for screenPoint: CGPoint) -> SIMD3<Float>? {
        guard let frame = arView.session.currentFrame,
              let depthData = frame.sceneDepth ?? frame.smoothedSceneDepth else { return nil }

        let depthMap = depthData.depthMap
        let dW = CVPixelBufferGetWidth(depthMap)
        let dH = CVPixelBufferGetHeight(depthMap)

        let nx = max(0, min(1, screenPoint.x / arView.bounds.width))
        let ny = max(0, min(1, screenPoint.y / arView.bounds.height))
        let px = Int(nx * CGFloat(dW))
        let py = Int(ny * CGFloat(dH))

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(depthMap)
        let dist = base.advanced(by: py * bpr).assumingMemoryBound(to: Float32.self)[px]
        guard dist > 0.1 && dist < 3.5 else { return nil }

        var t = matrix_identity_float4x4
        t.columns.3.z = -dist
        let world = matrix_multiply(frame.camera.transform, t)
        return simd_float3(world.columns.3.x, world.columns.3.y, world.columns.3.z)
    }
}
