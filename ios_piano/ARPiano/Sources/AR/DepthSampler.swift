import Foundation
import ARKit
import CoreVideo
import simd

/// Pose and size of the placed keyboard: a gravity-aligned rectangle lying on the surface.
/// Local axes: +x along the keys (low → high notes), +y up, +z toward the player.
struct PianoFrame {
    let position: SIMD3<Float>
    let yaw: Float
    let width: Float
    let depth: Float

    private let cosYaw: Float
    private let sinYaw: Float

    init(position: SIMD3<Float>, yaw: Float, width: Float, depth: Float) {
        self.position = position
        self.yaw = yaw
        self.width = width
        self.depth = depth
        self.cosYaw = cos(yaw)
        self.sinYaw = sin(yaw)
    }

    /// World point → keyboard-local meters (y = height above the surface).
    func toLocal(_ world: SIMD3<Float>) -> SIMD3<Float> {
        let d = world - position
        return SIMD3<Float>(d.x * cosYaw - d.z * sinYaw, d.y, d.x * sinYaw + d.z * cosYaw)
    }

    /// Keyboard-local meters → world point.
    func toWorld(_ local: SIMD3<Float>) -> SIMD3<Float> {
        return position + SIMD3<Float>(
            local.x * cosYaw + local.z * sinYaw,
            local.y,
            -local.x * sinYaw + local.z * cosYaw
        )
    }

    /// Keyboard-local meters → normalized (u, v) in [0, 1] over the key area.
    func uv(_ local: SIMD3<Float>) -> (u: Float, v: Float) {
        return (local.x / width + 0.5, local.z / depth + 0.5)
    }
}

/// Reads the LiDAR depth map of one ARFrame and converts pixels ↔ world points.
///
/// All 2D points are normalized coordinates of the raw camera image
/// (origin top-left, sensor/landscape orientation), which the depth map shares.
final class DepthSampler {
    private let depthMap: CVPixelBuffer
    private let width: Int
    private let height: Int
    private let fx: Float
    private let fy: Float
    private let cx: Float
    private let cy: Float
    private let cameraTransform: simd_float4x4
    private let viewMatrix: simd_float4x4

    private var base: UnsafeMutableRawPointer?
    private var bytesPerRow = 0

    init?(frame: ARFrame) {
        guard let depth = frame.sceneDepth else { return nil }
        let map = depth.depthMap
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else { return nil }

        let w = CVPixelBufferGetWidth(map)
        let h = CVPixelBufferGetHeight(map)
        let resolution = frame.camera.imageResolution
        guard w > 0, h > 0, resolution.width > 0, resolution.height > 0 else { return nil }

        depthMap = map
        width = w
        height = h

        // Intrinsics are given for the full-resolution image; scale them to the depth map.
        let scaleX = Float(w) / Float(resolution.width)
        let scaleY = Float(h) / Float(resolution.height)
        let k = frame.camera.intrinsics
        fx = k.columns.0.x * scaleX
        fy = k.columns.1.y * scaleY
        cx = k.columns.2.x * scaleX
        cy = k.columns.2.y * scaleY

        cameraTransform = frame.camera.transform
        viewMatrix = frame.camera.transform.inverse
    }

    /// Must be called before sampling; pair with `unlock()`.
    func lock() -> Bool {
        guard CVPixelBufferLockBaseAddress(depthMap, .readOnly) == kCVReturnSuccess else { return false }
        base = CVPixelBufferGetBaseAddress(depthMap)
        bytesPerRow = CVPixelBufferGetBytesPerRow(depthMap)
        if base == nil {
            CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
            return false
        }
        return true
    }

    func unlock() {
        guard base != nil else { return }
        base = nil
        CVPixelBufferUnlockBaseAddress(depthMap, .readOnly)
    }

    private func depth(x: Int, y: Int) -> Float? {
        guard let base = base, x >= 0, y >= 0, x < width, y < height else { return nil }
        let value = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float32.self)[x]
        guard value.isFinite, value > 0.05, value < 5.0 else { return nil }
        return value
    }

    /// Depth (meters along the optical axis) around a normalized image point.
    /// `quantile` picks from the sorted window: 0 = nearest value, 0.5 = median.
    func depth(at point: CGPoint, radius: Int, quantile: Float) -> Float? {
        let px = Int(Float(point.x) * Float(width))
        let py = Int(Float(point.y) * Float(height))
        guard px >= 0, py >= 0, px < width, py < height else { return nil }

        var values: [Float] = []
        values.reserveCapacity((2 * radius + 1) * (2 * radius + 1))
        for dy in -radius...radius {
            for dx in -radius...radius {
                if let value = depth(x: px + dx, y: py + dy) {
                    values.append(value)
                }
            }
        }
        guard !values.isEmpty else { return nil }
        values.sort()
        let index = min(values.count - 1, max(0, Int(Float(values.count - 1) * quantile)))
        return values[index]
    }

    /// World position of the image point seen at the given depth.
    func worldPoint(at point: CGPoint, depth: Float) -> SIMD3<Float> {
        let px = Float(point.x) * Float(width)
        let py = Float(point.y) * Float(height)
        let xImage = (px - cx) / fx * depth
        let yImage = (py - cy) / fy * depth
        // Image space (x right, y down, z forward) → ARKit camera space (x right, y up, z backward).
        let world = cameraTransform * SIMD4<Float>(xImage, -yImage, -depth, 1.0)
        return SIMD3<Float>(world.x, world.y, world.z)
    }

    /// Where the camera ray through an image point meets the horizontal plane at world height `planeY`.
    func planePoint(at point: CGPoint, planeY: Float) -> SIMD3<Float>? {
        let origin = SIMD3<Float>(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z)
        let direction = worldPoint(at: point, depth: 1.0) - origin
        guard abs(direction.y) > 1e-4 else { return nil }
        let t = (planeY - origin.y) / direction.y
        guard t > 0.05, t < 5.0 else { return nil }
        return origin + direction * t
    }

    /// Normalized image point where a world position is seen, if it is in front of the camera and in frame.
    func project(_ world: SIMD3<Float>) -> CGPoint? {
        let cam = viewMatrix * SIMD4<Float>(world.x, world.y, world.z, 1.0)
        let forward = -cam.z
        guard forward > 0.05 else { return nil }
        let px = fx * (cam.x / forward) + cx
        let py = fy * (-cam.y / forward) + cy
        let nx = px / Float(width)
        let ny = py / Float(height)
        guard nx >= 0.0, nx <= 1.0, ny >= 0.0, ny <= 1.0 else { return nil }
        return CGPoint(x: CGFloat(nx), y: CGFloat(ny))
    }
}
