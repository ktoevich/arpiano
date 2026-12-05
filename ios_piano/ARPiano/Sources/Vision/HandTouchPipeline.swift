import Foundation
import CoreGraphics
import CoreVideo
import ImageIO

/// Everything the hand pipeline needs from one ARFrame.
/// Holds the pixel buffers only, never the ARFrame itself, so ARKit can recycle frames.
struct HandFrameInput {
    let pixelBuffer: CVPixelBuffer
    let depth: DepthSampler?
    let orientation: CGImagePropertyOrientation
    let timestamp: TimeInterval
    let piano: PianoFrame?
}

struct FingerSample {
    let id: String
    let isThumb: Bool
    /// Fingertip in raw-image normalized coordinates (for the on-screen marker).
    let imagePoint: CGPoint
    /// Position over the keyboard (where the fingertip is if it touches the surface) and
    /// height (m) of the depth reading at the fingertip above the keyboard plane.
    /// Nil when there is no depth or the finger is away from the keyboard.
    let u: Float?
    let v: Float?
    let height: Float?
}

struct HandFrameResult {
    let timestamp: TimeInterval
    let fingers: [FingerSample]
    /// Median height (m) of the real surface around the keyboard relative to the keyboard
    /// plane, as seen by LiDAR this frame. Used to keep the piano exactly on the surface.
    let surfaceResidual: Float?
}

/// Vision finds the fingertips in 2D, LiDAR depth lifts them to 3D,
/// and the result is expressed in keyboard coordinates.
/// Used from a single background queue.
final class HandTouchPipeline {
    private let tracker = VisionHandPoseTracker()
    private var pointFilters: [String: OneEuroFilter2D] = [:]
    private var heightFilters: [String: OneEuroFilter1D] = [:]

    /// Height (m) of the tracked fingertip point above the surface while the finger is down.
    private static let fingertipHeight: Float = 0.008

    func process(_ input: HandFrameInput) -> HandFrameResult {
        let detected = tracker.detect(pixelBuffer: input.pixelBuffer, orientation: input.orientation)

        guard let depth = input.depth, let piano = input.piano, depth.lock() else {
            let fingers = detected.map { finger in
                FingerSample(id: finger.id, isThumb: finger.isThumb, imagePoint: finger.tip,
                             u: nil, v: nil, height: nil)
            }
            return HandFrameResult(timestamp: input.timestamp, fingers: fingers, surfaceResidual: nil)
        }
        defer { depth.unlock() }

        var fingers: [FingerSample] = []
        fingers.reserveCapacity(detected.count)

        for finger in detected {
            let pointFilter = pointFilters[finger.id] ?? OneEuroFilter2D(minCutoff: 3.0, beta: 0.6, dCutoff: 1.0)
            pointFilters[finger.id] = pointFilter
            let tip = pointFilter.filter(point: finger.tip, timestamp: input.timestamp)

            // Measure depth a little behind the very tip (toward the next joint): the tip
            // pixel itself often lands on the table next to the finger.
            var samplePoint = tip
            if let inner = finger.inner {
                samplePoint = CGPoint(
                    x: tip.x + (inner.x - finger.tip.x) * 0.35,
                    y: tip.y + (inner.y - finger.tip.y) * 0.35
                )
            }

            var u: Float?
            var v: Float?
            var height: Float?

            // Lower quartile of a 3×3 window = the finger rather than the table behind it.
            // The key under the finger comes from the camera ray alone (where the fingertip
            // is if it touches the surface): the depth reading swings by centimetres along
            // the ray when a finger lands and would drag the position across the keys.
            if let fingerDepth = depth.depth(at: samplePoint, radius: 1, quantile: 0.25),
               let contact = depth.planePoint(at: tip, planeY: piano.position.y + Self.fingertipHeight) {
                let local = piano.toLocal(depth.worldPoint(at: tip, depth: fingerDepth))
                let uv = piano.uv(piano.toLocal(contact))

                let nearKeyboard = uv.u > -0.1 && uv.u < 1.1 && uv.v > -0.25 && uv.v < 1.25
                if nearKeyboard && local.y > -0.05 && local.y < 0.25 {
                    let heightFilter = heightFilters[finger.id] ?? OneEuroFilter1D(minCutoff: 4.0, beta: 30.0, dCutoff: 1.0)
                    heightFilters[finger.id] = heightFilter
                    u = uv.u
                    v = uv.v
                    height = heightFilter.filter(local.y, timestamp: input.timestamp)
                }
            }

            fingers.append(FingerSample(id: finger.id, isThumb: finger.isThumb, imagePoint: tip,
                                        u: u, v: v, height: height))
        }

        return HandFrameResult(
            timestamp: input.timestamp,
            fingers: fingers,
            surfaceResidual: surfaceResidual(depth: depth, piano: piano)
        )
    }

    /// Looks at the bare surface in a ring just outside the keyboard and reports how far
    /// (in meters, along the vertical) it is from the keyboard plane.
    private func surfaceResidual(depth: DepthSampler, piano: PianoFrame) -> Float? {
        let margin: Float = 0.025
        let halfWidth = piano.width * 0.5
        let halfDepth = piano.depth * 0.5

        var residuals: [Float] = []
        residuals.reserveCapacity(16)

        func sample(x: Float, z: Float) {
            let world = piano.toWorld(SIMD3<Float>(x, 0.0, z))
            guard let imagePoint = depth.project(world),
                  let measured = depth.depth(at: imagePoint, radius: 1, quantile: 0.5) else { return }
            let seen = depth.worldPoint(at: imagePoint, depth: measured)
            let offset = piano.toLocal(seen).y
            // Anything further than 3 cm from the plane is a hand or an object, not the surface.
            if abs(offset) < 0.03 {
                residuals.append(offset)
            }
        }

        let steps = 7
        for i in 0..<steps {
            let x = -halfWidth * 0.92 + (piano.width * 0.92) * Float(i) / Float(steps - 1)
            // Far edge only: the player edge is where the hands and wrists are.
            sample(x: x, z: -halfDepth - margin)
            sample(x: x, z: -halfDepth - margin * 2.5)
        }
        sample(x: -halfWidth - margin, z: 0.0)
        sample(x: halfWidth + margin, z: 0.0)

        guard residuals.count >= 5 else { return nil }
        residuals.sort()
        return residuals[residuals.count / 2]
    }
}
