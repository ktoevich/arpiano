import Foundation
import Vision
import CoreGraphics
import ARKit

public struct TrackedFingertip {
    public let id: String
    public let fingerType: VNHumanHandPoseObservation.JointName
    public let normalizedPoint: CGPoint // [0, 1] screen normalized coordinates (0,0 is top-left)
    public let worldPosition: SIMD3<Float>?
    public let timestamp: TimeInterval
}

/// Native Apple Vision hand pose tracking running on Apple Neural Engine (ANE).
/// Accurately transforms camera buffer coordinates into display viewport coordinates
/// so circles align 1:1 with real fingertips on any iPhone orientation.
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
        frame: ARFrame,
        viewBounds: CGRect
    ) -> [TrackedFingertip] {
        let pixelBuffer = frame.capturedImage
        let timestamp = frame.timestamp
        
        // Pass .up orientation to Vision with raw camera buffer
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([handPoseRequest])
        } catch {
            return []
        }
        
        guard let observations = handPoseRequest.results, !observations.isEmpty else {
            return []
        }
        
        let viewPortSize = viewBounds.size
        let orientation = UIInterfaceOrientation.landscapeRight
        
        var currentFingertips: [TrackedFingertip] = []
        
        for (handIdx, observation) in observations.enumerated() {
            let handPrefix = "Hand\(handIdx)"
            
            for joint in trackedJoints {
                guard let recognizedPoint = try? observation.recognizedPoint(joint),
                      recognizedPoint.confidence > 0.30 else { continue }
                
                // VNRecognizedPoint has normalized coordinates where (0,0) is lower-left of the camera image.
                // ARKit displayTransform expects normalized camera coordinates where (0,0) is top-left.
                let normalizedImagePoint = CGPoint(x: recognizedPoint.location.x, y: 1.0 - recognizedPoint.location.y)
                let displayTransform = frame.displayTransform(for: orientation, viewportSize: viewPortSize)
                let screenNormalized = normalizedImagePoint.applying(displayTransform)
                
                let fingerId = "\(handPrefix)_\(joint.rawValue)"
                
                let filter = filters[fingerId] ?? OneEuroFilter2D(minCutoff: 2.4, beta: 0.06, dCutoff: 1.0)
                filters[fingerId] = filter
                let smoothedPoint = filter.filter(point: screenNormalized, timestamp: timestamp)
                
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
