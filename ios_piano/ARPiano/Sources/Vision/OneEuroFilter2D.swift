import Foundation
import CoreGraphics

/// 1-Euro adaptive low-pass filter for smooth fingertip tracking without tap lag.
public final class OneEuroFilter2D {
    private var minCutoff: Float
    private var beta: Float
    private var dCutoff: Float
    
    private var prevPoint: CGPoint?
    private var prevDerivative: CGPoint = .zero
    private var prevTimestamp: TimeInterval?
    
    public init(minCutoff: Float = 1.8, beta: Float = 0.035, dCutoff: Float = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }
    
    private func alpha(cutoff: Float, dt: Float) -> Float {
        let tau = 1.0 / (2.0 * Float.pi * max(cutoff, 1e-4))
        return 1.0 / (1.0 + tau / max(dt, 1e-4))
    }
    
    public func filter(point: CGPoint, timestamp: TimeInterval) -> CGPoint {
        guard let pPrev = prevPoint, let tPrev = prevTimestamp else {
            prevPoint = point
            prevTimestamp = timestamp
            return point
        }
        
        let dt = Float(timestamp - tPrev)
        if dt <= 1e-5 { return pPrev }
        if dt > 0.35 {
            // Gap in tracking: reset filter
            prevPoint = point
            prevDerivative = .zero
            prevTimestamp = timestamp
            return point
        }
        
        let dx = Float(point.x - pPrev.x) / dt
        let dy = Float(point.y - pPrev.y) / dt
        
        let aD = alpha(cutoff: dCutoff, dt: dt)
        let dHatX = aD * dx + (1.0 - aD) * Float(prevDerivative.x)
        let dHatY = aD * dy + (1.0 - aD) * Float(prevDerivative.y)
        
        let cutoffX = minCutoff + beta * abs(dHatX)
        let cutoffY = minCutoff + beta * abs(dHatY)
        
        let aX = alpha(cutoff: cutoffX, dt: dt)
        let aY = alpha(cutoff: cutoffY, dt: dt)
        
        let xHat = aX * Float(point.x) + (1.0 - aX) * Float(pPrev.x)
        let yHat = aY * Float(point.y) + (1.0 - aY) * Float(pPrev.y)
        
        let smoothed = CGPoint(x: CGFloat(xHat), y: CGFloat(yHat))
        prevPoint = smoothed
        prevDerivative = CGPoint(x: CGFloat(dHatX), y: CGFloat(dHatY))
        prevTimestamp = timestamp
        return smoothed
    }
}
