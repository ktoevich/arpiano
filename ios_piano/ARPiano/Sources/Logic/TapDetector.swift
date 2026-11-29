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

/// Kinematic downward strike + deceleration detector adapted for iOS AR / Vision coordinates.
public final class TapDetector {
    public let keyboard: PianoKeyboardModel
    public var sensitivity: Float // [0.1 .. 1.0]
    public var cooldownDuration: TimeInterval
    
    private struct FingerState {
        var state: String = "IDLE" // "IDLE" or "PRESSED"
        var activeNote: PianoKey?
        var prevV: Float?
        var prevTimestamp: TimeInterval?
        var peakDownVy: Float = 0.0
        var peakTime: TimeInterval = 0.0
        var lastTapTime: TimeInterval = -10.0
        var lastSeenTime: TimeInterval = 0.0
        var pressedV: Float = 0.0
    }
    
    private var fingerStates: [String: FingerState] = [:]
    private var activeKeyHolders: [String: Set<String>] = [:]
    
    public init(keyboard: PianoKeyboardModel, sensitivity: Float = 0.65, cooldown: TimeInterval = 0.08) {
        self.keyboard = keyboard
        self.sensitivity = max(0.1, min(1.0, sensitivity))
        self.cooldownDuration = cooldown
    }
    
    private var strikeThreshold: Float {
        // Higher sensitivity = lower speed threshold required to trigger tap
        return 1.80 - 1.25 * sensitivity
    }
    
    public var activeNotes: Set<String> {
        return Set(activeKeyHolders.filter { !$0.value.isEmpty }.keys)
    }
    
    public func update(fingersUV: [(id: String, u: Float, v: Float, timestamp: TimeInterval)]) -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        var seenIds = Set<String>()
        let strikeThresh = strikeThreshold
        
        for (fid, u, v, ts) in fingersUV {
            seenIds.insert(fid)
            var fstate = fingerStates[fid] ?? FingerState()
            let key = keyboard.keyAt(u: u, v: v)
            
            var vy: Float = 0.0
            if let prevV = fstate.prevV, let prevTs = fstate.prevTimestamp {
                let dt = Float(ts - prevTs)
                if dt >= 1e-4 && dt <= 0.25 {
                    vy = (v - prevV) / dt // Normalized speed along key length
                }
            }
            
            // Peak downward speed tracking
            if ts - fstate.peakTime > 0.16 {
                fstate.peakDownVy *= 0.4
            }
            if vy >= fstate.peakDownVy {
                fstate.peakDownVy = vy
                fstate.peakTime = ts
            } else if vy < 0.0 {
                fstate.peakDownVy = max(0.0, fstate.peakDownVy * 0.5)
            }
            
            fstate.prevV = v
            fstate.prevTimestamp = ts
            fstate.lastSeenTime = ts
            
            if fstate.state == "IDLE" {
                let armed = fstate.peakDownVy >= strikeThresh
                let decelerated = (vy <= fstate.peakDownVy * 0.45 || vy <= 0.30)
                let cooldownOk = (ts - fstate.lastTapTime) >= cooldownDuration
                
                if let targetKey = key, armed && decelerated && cooldownOk {
                    let vel = computeVelocity(peakVy: fstate.peakDownVy, threshold: strikeThresh)
                    fstate.state = "PRESSED"
                    fstate.activeNote = targetKey
                    fstate.pressedV = v
                    fstate.lastTapTime = ts
                    fstate.peakDownVy = 0.0
                    
                    var holders = activeKeyHolders[targetKey.name] ?? Set<String>()
                    let wasEmpty = holders.isEmpty
                    holders.insert(fid)
                    activeKeyHolders[targetKey.name] = holders
                    
                    if wasEmpty {
                        events.append(PianoTapEvent(type: .noteOn, key: targetKey, fingerId: fid, velocity: vel))
                    }
                }
            } else {
                // PRESSED: check release condition (finger moving back up or left key bounds)
                let lifted = v < (fstate.pressedV - 0.05)
                let movedUpFast = vy < -0.6
                let offKey = (key?.name != fstate.activeNote?.name)
                
                if lifted || movedUpFast || offKey {
                    if let releasedKey = fstate.activeNote {
                        var holders = activeKeyHolders[releasedKey.name] ?? Set<String>()
                        holders.remove(fid)
                        activeKeyHolders[releasedKey.name] = holders
                        if holders.isEmpty {
                            events.append(PianoTapEvent(type: .noteOff, key: releasedKey, fingerId: fid, velocity: 0.0))
                        }
                    }
                    fstate.state = "IDLE"
                    fstate.activeNote = nil
                }
            }
            
            fingerStates[fid] = fstate
        }
        
        // Release fingers that disappeared from frame
        for (fid, var fstate) in fingerStates {
            if !seenIds.contains(fid) {
                if fstate.state == "PRESSED", let note = fstate.activeNote {
                    var holders = activeKeyHolders[note.name] ?? Set<String>()
                    holders.remove(fid)
                    activeKeyHolders[note.name] = holders
                    if holders.isEmpty {
                        events.append(PianoTapEvent(type: .noteOff, key: note, fingerId: fid, velocity: 0.0))
                    }
                    fstate.state = "IDLE"
                    fstate.activeNote = nil
                    fingerStates[fid] = fstate
                }
            }
        }
        
        return events
    }
    
    private func computeVelocity(peakVy: Float, threshold: Float) -> Float {
        let high = max(threshold + 0.5, threshold * 2.8)
        let ratio = (peakVy - threshold) / (high - threshold)
        return max(0.3, min(1.0, 0.3 + 0.7 * ratio))
    }
}
