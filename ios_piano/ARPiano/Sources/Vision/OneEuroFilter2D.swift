import Foundation
import CoreGraphics

/// 1-Euro adaptive low-pass filter for a scalar signal:
/// heavy smoothing while the value is still, almost none while it moves fast.
public final class OneEuroFilter1D {
    private let minCutoff: Float
    private let beta: Float
    private let dCutoff: Float

    private var prevValue: Float?
    private var prevDerivative: Float = 0.0
    private var prevTimestamp: TimeInterval = 0.0

    public init(minCutoff: Float = 1.8, beta: Float = 0.035, dCutoff: Float = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    private func alpha(cutoff: Float, dt: Float) -> Float {
        let tau = 1.0 / (2.0 * Float.pi * max(cutoff, 1e-4))
        return 1.0 / (1.0 + tau / max(dt, 1e-4))
    }

    public func reset() {
        prevValue = nil
        prevDerivative = 0.0
    }

    public func filter(_ value: Float, timestamp: TimeInterval) -> Float {
        guard let previous = prevValue else {
            prevValue = value
            prevTimestamp = timestamp
            return value
        }

        let dt = Float(timestamp - prevTimestamp)
        if dt <= 1e-5 { return previous }
        if dt > 0.35 {
            // Gap in tracking: restart the filter.
            prevValue = value
            prevDerivative = 0.0
            prevTimestamp = timestamp
            return value
        }

        let rawDerivative = (value - previous) / dt
        let aD = alpha(cutoff: dCutoff, dt: dt)
        let derivative = aD * rawDerivative + (1.0 - aD) * prevDerivative

        let a = alpha(cutoff: minCutoff + beta * abs(derivative), dt: dt)
        let smoothed = a * value + (1.0 - a) * previous

        prevValue = smoothed
        prevDerivative = derivative
        prevTimestamp = timestamp
        return smoothed
    }
}

/// 1-Euro filter for a 2D point (two independent scalar filters).
public final class OneEuroFilter2D {
    private let xFilter: OneEuroFilter1D
    private let yFilter: OneEuroFilter1D

    public init(minCutoff: Float = 1.8, beta: Float = 0.035, dCutoff: Float = 1.0) {
        xFilter = OneEuroFilter1D(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        yFilter = OneEuroFilter1D(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
    }

    public func filter(point: CGPoint, timestamp: TimeInterval) -> CGPoint {
        let x = xFilter.filter(Float(point.x), timestamp: timestamp)
        let y = yFilter.filter(Float(point.y), timestamp: timestamp)
        return CGPoint(x: CGFloat(x), y: CGFloat(y))
    }
}
