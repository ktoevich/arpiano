import Foundation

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

/// One fingertip measurement in keyboard space.
public struct FingerObservation {
    public let id: String
    /// [0, 1] position along the keyboard (left → right).
    public let u: Float
    /// [0, 1] position along the key length (far edge → player edge).
    public let v: Float
    /// Height in meters above the "finger resting on the surface" level
    /// (≈ 0 when the finger touches the table, positive when lifted).
    public let height: Float
    public let timestamp: TimeInterval

    public init(id: String, u: Float, v: Float, height: Float, timestamp: TimeInterval) {
        self.id = id
        self.u = u
        self.v = v
        self.height = height
        self.timestamp = timestamp
    }
}

/// Converts per-finger height measurements into note on / note off events.
///
/// A note starts when a finger comes down to the surface (height ≤ `contactThreshold`)
/// after having been at least `hysteresis` higher, and ends when the finger rises above
/// `releaseThreshold`, slides off the key, or disappears from view.
/// Fingers that are already resting on the surface when first seen never trigger.
public final class TapDetector {
    public var keyboard: PianoKeyboardModel

    /// Height (m) below which a finger counts as touching the surface.
    public var contactThreshold: Float
    /// Extra height (m) a finger has to travel to re-arm / release.
    public var hysteresis: Float
    public var releaseThreshold: Float { contactThreshold + hysteresis }

    /// Minimum time between two presses of the same finger.
    public var retriggerInterval: TimeInterval = 0.06
    /// How long a finger may be missing from the camera before its note is released.
    public var lostFingerGrace: TimeInterval = 0.12

    private struct FingerState {
        var pressedKey: PianoKey?
        var peakHeight: Float
        var lastHeight: Float
        var lastTimestamp: TimeInterval
        var downSpeed: Float = 0.0
        var lastPressTime: TimeInterval = -10.0
    }

    private var fingers: [String: FingerState] = [:]
    private var holders: [Int: Set<String>] = [:] // midi → finger ids holding the key

    public init(keyboard: PianoKeyboardModel, contactThreshold: Float = 0.008, hysteresis: Float = 0.007) {
        self.keyboard = keyboard
        self.contactThreshold = contactThreshold
        self.hysteresis = hysteresis
    }

    /// Names of the notes currently held by at least one finger.
    public var activeNotes: Set<String> {
        var result = Set<String>()
        for (midi, ids) in holders where !ids.isEmpty {
            result.insert(PianoKeyboardModel.noteName(midi: midi))
        }
        return result
    }

    /// Ids of the fingers currently pressing a key.
    public var pressedFingerIds: Set<String> {
        var result = Set<String>()
        for (id, state) in fingers where state.pressedKey != nil {
            result.insert(id)
        }
        return result
    }

    public func update(observations: [FingerObservation], timestamp: TimeInterval) -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        var seen = Set<String>()

        for obs in observations {
            seen.insert(obs.id)

            var state = fingers[obs.id] ?? FingerState(
                pressedKey: nil,
                peakHeight: obs.height,
                lastHeight: obs.height,
                lastTimestamp: obs.timestamp
            )

            let dt = Float(obs.timestamp - state.lastTimestamp)
            if dt > 0.3 {
                // Tracking gap: forget motion history so a stale peak cannot fire a note.
                if let key = state.pressedKey {
                    release(key: key, fingerId: obs.id, events: &events)
                    state.pressedKey = nil
                }
                state.peakHeight = obs.height
                state.downSpeed = 0.0
            } else if dt > 1e-4 {
                let instantaneous = (state.lastHeight - obs.height) / dt
                state.downSpeed = max(state.downSpeed * 0.6, instantaneous)
            }
            state.lastHeight = obs.height
            state.lastTimestamp = obs.timestamp

            if let key = state.pressedKey {
                // Small margin so jitter on a key border does not cut the note.
                let stillOnKey = key.contains(
                    u: obs.u, v: obs.v,
                    uMargin: keyboard.whiteKeyU * 0.25, vMargin: 0.08
                )
                if obs.height > releaseThreshold || !stillOnKey {
                    release(key: key, fingerId: obs.id, events: &events)
                    state.pressedKey = nil
                    state.peakHeight = obs.height
                }
            } else {
                state.peakHeight = max(state.peakHeight, obs.height)

                if obs.height <= contactThreshold {
                    let travelled = state.peakHeight - obs.height
                    let rested = (obs.timestamp - state.lastPressTime) >= retriggerInterval
                    if travelled >= hysteresis, rested, let key = keyboard.keyAt(u: obs.u, v: obs.v) {
                        var ids = holders[key.midiNote] ?? Set<String>()
                        let wasEmpty = ids.isEmpty
                        ids.insert(obs.id)
                        holders[key.midiNote] = ids
                        if wasEmpty {
                            events.append(PianoTapEvent(
                                type: .noteOn,
                                key: key,
                                fingerId: obs.id,
                                velocity: Self.velocity(forDownSpeed: state.downSpeed)
                            ))
                        }
                        state.pressedKey = key
                        state.lastPressTime = obs.timestamp
                    }
                    // The downstroke is consumed whether or not it produced a note.
                    state.peakHeight = obs.height
                    state.downSpeed = 0.0
                }
            }

            fingers[obs.id] = state
        }

        // Fingers that left the camera view (or the keyboard area).
        for id in Array(fingers.keys) where !seen.contains(id) {
            guard let state = fingers[id] else { continue }
            if timestamp - state.lastTimestamp > lostFingerGrace {
                if let key = state.pressedKey {
                    release(key: key, fingerId: id, events: &events)
                }
                fingers[id] = nil
            }
        }

        return events
    }

    /// Releases every held note and forgets all finger history.
    public func releaseAll() -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        for (id, state) in fingers {
            if let key = state.pressedKey {
                release(key: key, fingerId: id, events: &events)
            }
        }
        fingers.removeAll()
        holders.removeAll()
        return events
    }

    private func release(key: PianoKey, fingerId: String, events: inout [PianoTapEvent]) {
        var ids = holders[key.midiNote] ?? Set<String>()
        guard ids.contains(fingerId) else { return }
        ids.remove(fingerId)
        if ids.isEmpty {
            holders[key.midiNote] = nil
            events.append(PianoTapEvent(type: .noteOff, key: key, fingerId: fingerId, velocity: 0.0))
        } else {
            holders[key.midiNote] = ids
        }
    }

    /// Maps the downward finger speed (m/s) to a note velocity in [0.35, 1.0].
    private static func velocity(forDownSpeed speed: Float) -> Float {
        let ratio = (speed - 0.05) / 0.45
        return max(0.35, min(1.0, 0.35 + 0.65 * ratio))
    }
}
