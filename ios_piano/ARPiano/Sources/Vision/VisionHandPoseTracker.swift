import Foundation
import Vision
import CoreGraphics
import CoreVideo
import ImageIO

/// One fingertip found by Vision.
/// Points are normalized coordinates of the raw camera image (origin top-left, sensor orientation).
struct DetectedFinger {
    /// Stable across frames: hand side + finger name, e.g. "R-index".
    let id: String
    let isThumb: Bool
    let tip: CGPoint
    /// The joint just behind the tip (toward the palm), when Vision is confident about it.
    let inner: CGPoint?
}

/// Apple Vision hand-pose detection (up to two hands, five fingertips each).
final class VisionHandPoseTracker {
    private let request: VNDetectHumanHandPoseRequest

    private static let fingers: [(name: String, tip: VNHumanHandPoseObservation.JointName, inner: VNHumanHandPoseObservation.JointName)] = [
        ("thumb", .thumbTip, .thumbIP),
        ("index", .indexTip, .indexDIP),
        ("middle", .middleTip, .middleDIP),
        ("ring", .ringTip, .ringDIP),
        ("little", .littleTip, .littleDIP)
    ]

    private static let minConfidence: Float = 0.3

    init() {
        request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
    }

    /// `orientation` tells Vision how to turn the buffer so it is upright for the user;
    /// results are converted back to raw-image coordinates.
    func detect(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> [DetectedFinger] {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        guard let observations = request.results, !observations.isEmpty else { return [] }

        var result: [DetectedFinger] = []
        var usedLabels = Set<String>()

        for observation in observations {
            guard let points = try? observation.recognizedPoints(.all) else { continue }

            // Vision's hand order changes from frame to frame, so identify hands by side.
            var label: String
            switch observation.chirality {
            case .left: label = "L"
            case .right: label = "R"
            default: label = "U"
            }
            if usedLabels.contains(label) {
                label += "2"
            }
            usedLabels.insert(label)

            for finger in Self.fingers {
                guard let tip = points[finger.tip], tip.confidence >= Self.minConfidence else { continue }

                var inner: CGPoint?
                if let joint = points[finger.inner], joint.confidence >= Self.minConfidence {
                    inner = Self.rawImagePoint(joint.location, orientation: orientation)
                }

                result.append(DetectedFinger(
                    id: "\(label)-\(finger.name)",
                    isThumb: finger.name == "thumb",
                    tip: Self.rawImagePoint(tip.location, orientation: orientation),
                    inner: inner
                ))
            }
        }
        return result
    }

    /// Vision point (normalized, origin bottom-left of the *oriented* image)
    /// → normalized point in the raw buffer (origin top-left).
    private static func rawImagePoint(_ point: CGPoint, orientation: CGImagePropertyOrientation) -> CGPoint {
        let x = point.x
        let y = 1.0 - point.y // top-left origin in the oriented image

        switch orientation {
        case .down:
            return CGPoint(x: 1.0 - x, y: 1.0 - y)
        case .right:
            // Raw image is turned 90° clockwise to become upright.
            return CGPoint(x: y, y: 1.0 - x)
        case .left:
            // Raw image is turned 90° counter-clockwise to become upright.
            return CGPoint(x: 1.0 - y, y: x)
        default:
            return CGPoint(x: x, y: y)
        }
    }
}
