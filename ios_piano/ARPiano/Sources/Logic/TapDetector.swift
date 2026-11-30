import Foundation
import CoreGraphics

public struct PianoTapEvent {
    public enum EventType {
        case noteOn
        case noteOff
    }
    public let type: EventType
    public let key: PianoKey
    public let fingerId: String
    public let velocity: Float
}

public struct Finger3DObservation {
    public let id: String
    public let u: Float           // [0, 1] normalized horizontal position along keyboard
    public let v: Float           // [0, 1] normalized vertical position along key length
    public let heightAboveDesk: Float // Distance in meters (positive = above desk surface)
    public let timestamp: TimeInterval
    
    public init(id: String, u: Float, v: Float, heightAboveDesk: Float, timestamp: TimeInterval) {
        self.id = id
        self.u = u
        self.v = v
        self.heightAboveDesk = heightAboveDesk
        self.timestamp = timestamp
    }
}

/// Robust 3D height proximity + downward impact strike detector.
/// Eliminates false phantom triggers in the air and avoids missed strikes.
public final class TapDetector {
    public let keyboard: PianoKeyboardModel
    public var sensitivity: Float // [0.1 .. 1.0]
    public var cooldownDuration: TimeInterval
    
    // Physical contact threshold in meters (e.g. 0.025 = 2.5 cm from surface)
    public var contactThresholdMeters: Float = 0.025
    public var releaseThresholdMeters: Float = 0.038
    
    private struct FingerState {
        var state: String = "IDLE" // "IDLE" or "PRESSED"
        var activeKey: PianoKey?
        var prevHeight: Float?
        var prevTimestamp: TimeInterval?
        var peakDownVelocity: Float = 0.0
        var peakTime: TimeInterval = 0.0
        var lastTapTime: TimeInterval = -10.0
        var lastSeenTime: TimeInterval = 0.0
    }
    
    private var fingerStates: [String: FingerState] = [:]
    private var activeKeyHolders: [String: Set<String>] = [:]
    
    public init(keyboard: PianoKeyboardModel, sensitivity: Float = 0.65, cooldown: TimeInterval = 0.05) {
        self.keyboard = keyboard
        self.sensitivity = max(0.1, min(1.0, sensitivity))
        self.cooldownDuration = cooldown
    }
    
    public var activeNotes: Set<String> {
        return Set(activeKeyHolders.filter { !$0.value.isEmpty }.keys)
    }
    
    public func update(observations: [Finger3DObservation]) -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        var seenIds = Set<String>()
        
        // Speed threshold: higher sensitivity requires softer tap speed (m/s)
        let minDownwardSpeed: Float = 0.08 * (1.25 - 0.7 * sensitivity)
        
        for obs in observations {
            seenIds.insert(obs.id)
            var fstate = fingerStates[obs.id] ?? FingerState()
            let key = keyboard.keyAt(u: obs.u, v: obs.v)
            
            // Calculate downward velocity in meters/second (-dh/dt)
            var downVelocity: Float = 0.0
            if let prevH = fstate.prevHeight, let prevTs = fstate.prevTimestamp {
                let dt = Float(obs.timestamp - prevTs)
                if dt >= 1e-4 && dt <= 0.25 {
                    downVelocity = (prevH - obs.heightAboveDesk) / dt
                }
            }
            
            // Keep track of peak downward stroke speed
            if obs.timestamp - fstate.peakTime > 0.16 {
                fstate.peakDownVelocity *= 0.5
            }
            if downVelocity >= fstate.peakDownVelocity {
                fstate.peakDownVelocity = downVelocity
                fstate.peakTime = obs.timestamp
            } else if downVelocity < 0.0 {
                // Moving upward resets downward momentum
                fstate.peakDownVelocity = max(0.0, fstate.peakDownVelocity * 0.4)
            }
            
            fstate.prevHeight = obs.heightAboveDesk
            fstate.prevTimestamp = obs.timestamp
            fstate.lastSeenTime = obs.timestamp
            
            if fstate.state == "IDLE" {
                // Must be physically close to desk surface (< threshold)
                let isNearSurface = obs.heightAboveDesk <= contactThresholdMeters
                // Either downward impact OR firm contact on key surface
                let hadDownwardStrike = fstate.peakDownVelocity >= minDownwardSpeed
                let decelerated = downVelocity <= fstate.peakDownVelocity * 0.55 || downVelocity <= 0.05
                let directContact = obs.heightAboveDesk <= (contactThresholdMeters * 0.6)
                let cooldownOk = (obs.timestamp - fstate.lastTapTime) >= cooldownDuration
                
                if let targetKey = key, isNearSurface && ((hadDownwardStrike && decelerated) || directContact) && cooldownOk {
                    let vel = computeVelocity(peakSpeed: max(fstate.peakDownVelocity, 0.15))
                    fstate.state = "PRESSED"
                    fstate.activeKey = targetKey
                    fstate.lastTapTime = obs.timestamp
                    fstate.peakDownVelocity = 0.0
                    
                    var holders = activeKeyHolders[targetKey.name] ?? Set<String>()
                    let wasEmpty = holders.isEmpty
                    holders.insert(obs.id)
                    activeKeyHolders[targetKey.name] = holders
                    
                    if wasEmpty {
                        events.append(PianoTapEvent(type: .noteOn, key: targetKey, fingerId: obs.id, velocity: vel))
                    }
                }
            } else {
                // In PRESSED state: release if lifted above surface or moved off key
                let liftedAboveDesk = obs.heightAboveDesk > releaseThresholdMeters
                let movingUpFast = downVelocity < -0.12
                let offKey = (key?.name != fstate.activeKey?.name)
                
                if liftedAboveDesk || movingUpFast || offKey {
                    if let releasedKey = fstate.activeKey {
                        var holders = activeKeyHolders[releasedKey.name] ?? Set<String>()
                        holders.remove(obs.id)
                        activeKeyHolders[releasedKey.name] = holders
                        if holders.isEmpty {
                            events.append(PianoTapEvent(type: .noteOff, key: releasedKey, fingerId: obs.id, velocity: 0.0))
                        }
                    }
                    fstate.state = "IDLE"
                    fstate.activeKey = nil
                }
            }
            
            fingerStates[obs.id] = fstate
        }
        
        // Release notes for fingers that left camera view
        for (fid, var fstate) in fingerStates {
            if !seenIds.contains(fid) {
                if fstate.state == "PRESSED", let note = fstate.activeKey {
                    var holders = activeKeyHolders[note.name] ?? Set<String>()
                    holders.remove(fid)
                    activeKeyHolders[note.name] = holders
                    if holders.isEmpty {
                        events.append(PianoTapEvent(type: .noteOff, key: note, fingerId: fid, velocity: 0.0))
                    }
                    fstate.state = "IDLE"
                    fstate.activeKey = nil
                    fingerStates[fid] = fstate
                }
            }
        }
        
        return events
    }
    
    private func computeVelocity(peakSpeed: Float) -> Float {
        // Map 0.1 m/s .. 0.8 m/s to MIDI velocity [0.3 .. 1.0]
        let ratio = (peakSpeed - 0.1) / 0.7
        return max(0.35, min(1.0, 0.35 + 0.65 * ratio))
    }
}
