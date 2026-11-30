import Foundation
import Vision
import CoreGraphics
import ARKit

public struct TrackedFingertip {
    public let id: String
    public let fingerType: VNHumanHandPoseObservation.JointName
    public let normalizedPoint: CGPoint // [0, 1] screen normalized coordinates
    public let worldPosition: SIMD3<Float>?
    public let timestamp: TimeInterval
}

/// Native Apple Vision hand pose tracking running on Apple Neural Engine (ANE).
/// Uses correct camera orientation mapping and responsive 1-Euro filtering.
public final class VisionHandPoseTracker {
    public private(set) var fingertips: [TrackedFingertip] = []
    
    private let handPoseRequest: VNDetectHumanHandPoseRequest
    private var filters: [String: OneEuroFilter2D] = [:]
    
    // Fingertips tracked for piano playing
    private let trackedJoints: [VNHumanHandPoseObservation.JointName] = [
        .thumbTip,
        .indexTip,
        .middleTip,
        .ringTip,
        .littleTip
    ]
    
    public init() {
        handPoseRequest = VNDetectHumanHandPoseRequest()
        handPoseRequest.maximumHandCount = 2
    }
    
    public func processFrame(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval,
        orientation: CGImagePropertyOrientation = .right
    ) -> [TrackedFingertip] {
        // Landscape or Portrait camera frames from ARKit typically have .right orientation
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([handPoseRequest])
        } catch {
            return []
        }
        
        guard let observations = handPoseRequest.results, !observations.isEmpty else {
            return []
        }
        
        var currentFingertips: [TrackedFingertip] = []
        
        for (handIdx, observation) in observations.enumerated() {
            let handPrefix = "Hand\(handIdx)"
            
            for joint in trackedJoints {
                guard let recognizedPoint = try? observation.recognizedPoint(joint),
                      recognizedPoint.confidence > 0.35 else { continue }
                
                // Vision normalized coordinates (origin is lower-left) -> Screen coordinates (origin is top-left)
                let rawPoint = CGPoint(x: recognizedPoint.location.x, y: 1.0 - recognizedPoint.location.y)
                let fingerId = "\(handPrefix)_\(joint.rawValue)"
                
                let filter = filters[fingerId] ?? OneEuroFilter2D(minCutoff: 2.2, beta: 0.05, dCutoff: 1.0)
                filters[fingerId] = filter
                let smoothedPoint = filter.filter(point: rawPoint, timestamp: timestamp)
                
                let tip = TrackedFingertip(
                    id: fingerId,
                    fingerType: joint,
                    normalizedPoint: smoothedPoint,
                    worldPosition: nil,
                    timestamp: timestamp
                )
                currentFingertips.append(tip)
            }
        }
        
        self.fingertips = currentFingertips
        return currentFingertips
    }
}
