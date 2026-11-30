import Foundation
import Vision
import CoreGraphics
import ARKit
import UIKit

public struct TrackedFingertip {
    public let id: String
    public let fingerType: VNHumanHandPoseObservation.JointName
    public let normalizedPoint: CGPoint  // [0,1] screen normalized, (0,0)=top-left
    public let worldPosition: SIMD3<Float>?
    public let timestamp: TimeInterval
}

/// Native Apple Vision hand pose tracking.
/// Correctly maps camera-space Vision coordinates → display viewport for any device orientation.
public final class VisionHandPoseTracker {
    public private(set) var fingertips: [TrackedFingertip] = []

    private let handPoseRequest: VNDetectHumanHandPoseRequest
    private var filters: [String: OneEuroFilter2D] = [:]

    private let trackedJoints: [VNHumanHandPoseObservation.JointName] = [
        .thumbTip, .indexTip, .middleTip, .ringTip, .littleTip
    ]

    public init() {
        handPoseRequest = VNDetectHumanHandPoseRequest()
        handPoseRequest.maximumHandCount = 2
    }

    public func processFrame(
        frame: ARFrame,
        viewBounds: CGRect,
        orientation: UIInterfaceOrientation
    ) -> [TrackedFingertip] {
        let pixelBuffer = frame.capturedImage
        let timestamp = frame.timestamp

        // Vision expects camera buffer in portrait upright.
        // Use .right so Vision coordinates match ARKit camera orientation.
        let cgOrientation: CGImagePropertyOrientation = {
            switch orientation {
            case .landscapeLeft:   return .downMirrored
            case .landscapeRight:  return .up
            case .portraitUpsideDown: return .left
            default:               return .right  // portrait
            }
        }()

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: cgOrientation, options: [:])
        do {
            try handler.perform([handPoseRequest])
        } catch {
            return []
        }

        guard let observations = handPoseRequest.results, !observations.isEmpty else { return [] }

        // ARKit displayTransform maps normalized image coords (0,0 top-left) to viewport
        let viewportSize = viewBounds.size
        let displayTransform = frame.displayTransform(for: orientation, viewportSize: viewportSize)

        var result: [TrackedFingertip] = []

        for (handIdx, obs) in observations.enumerated() {
            let prefix = "Hand\(handIdx)"
            for joint in trackedJoints {
                guard let pt = try? obs.recognizedPoint(joint), pt.confidence > 0.35 else { continue }

                // Vision gives (0,0) at bottom-left of camera image.
                // Flip Y so (0,0) is top-left, then apply displayTransform for the actual orientation.
                let imageNorm = CGPoint(x: pt.location.x, y: 1.0 - pt.location.y)
                let screenNorm = imageNorm.applying(displayTransform)

                // Clamp to [0,1]
                let clamped = CGPoint(x: max(0, min(1, screenNorm.x)),
                                      y: max(0, min(1, screenNorm.y)))

                let fid = "\(prefix)_\(joint.rawValue)"
                var filter = filters[fid] ?? OneEuroFilter2D(minCutoff: 2.0, beta: 0.08, dCutoff: 1.0)
                let smoothed = filter.filter(point: clamped, timestamp: timestamp)
                filters[fid] = filter

                result.append(TrackedFingertip(
                    id: fid,
                    fingerType: joint,
                    normalizedPoint: smoothed,
                    worldPosition: nil,
                    timestamp: timestamp
                ))
            }
        }

        self.fingertips = result
        return result
    }
}
