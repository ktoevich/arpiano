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
    /// Height in meters of the depth reading at the fingertip above the surface
    /// (positive while hovering, drops below zero when the finger lands).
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
/// Recordings of the depth sensor show that a finger hovering over the keys reads
/// clearly above the surface (roughly +5…+40 mm, noisy), while a finger that lands on
/// the table makes the reading plunge *below* the surface (−5…−20 mm) within a frame
/// or two and stay there for as long as it is down. A touch is therefore this plunge:
///
/// - a note starts when the height falls to `contactThreshold` or lower, having been at
///   least `strokeDrop` higher within the last `strokeWindow` seconds;
/// - it ends when the finger rises by `hysteresis` above the lowest height it was held
///   at, slides off the key, or disappears from view.
///
/// Readings just under the threshold need a second sample to count, and a marginal lift
/// needs a second sample to release, so single noisy samples rarely start or cut a note.
/// Fingers that are already down when first seen never trigger.
public final class TapDetector {
    public var keyboard: PianoKeyboardModel

    /// Height (m, relative to the surface; normally negative) a reading must fall to.
    public var contactThreshold: Float
    /// Height (m) a finger has to rise above its held level to release the note.
    public var hysteresis: Float
    /// Below this height (m) an unpressed finger is shown as close to the surface.
    public var releaseThreshold: Float { contactThreshold + hysteresis }

    /// How far (m) the reading has to fall within `strokeWindow` to count as a press.
    public var strokeDrop: Float = 0.008
    public var strokeWindow: TimeInterval = 0.25
    /// A reading this far (m) under the threshold fires without a confirming sample.
    public var confirmDepth: Float = 0.004

    /// Minimum time between two presses of the same finger.
    public var retriggerInterval: TimeInterval = 0.06
    /// How long a finger may be missing from the camera before its note is released.
    public var lostFingerGrace: TimeInterval = 0.12

    private struct FingerState {
        var pressedKey: PianoKey?
        /// Lowest height seen while holding the current key.
        var heldLevel: Float = 0.0
        /// Recent heights of the unpressed finger (each the lower of two consecutive
        /// samples, so one high outlier cannot fake a downstroke).
        var recent: [(time: TimeInterval, height: Float)] = []
        var lastHeight: Float
        var lastTimestamp: TimeInterval
        var wasInZone = false
        var wasAboveRelease = false
        var downSpeed: Float = 0.0
        var lastPressTime: TimeInterval = -10.0

        mutating func restartMotion() {
            recent.removeAll(keepingCapacity: true)
            downSpeed = 0.0
            wasInZone = false
            wasAboveRelease = false
        }
    }

    private var fingers: [String: FingerState] = [:]
    private var holders: [Int: Set<String>] = [:] // midi → finger ids holding the key

    public init(keyboard: PianoKeyboardModel, contactThreshold: Float = -0.003, hysteresis: Float = 0.007) {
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

    /// Highest recent height (m) of an unpressed finger: what a downstroke is measured from.
    public func strokePeak(for fingerId: String) -> Float? {
        return fingers[fingerId]?.recent.map { $0.height }.max()
    }

    public func update(observations: [FingerObservation], timestamp: TimeInterval) -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        var seen = Set<String>()

        for obs in observations {
            seen.insert(obs.id)
            let height = obs.height

            var state = fingers[obs.id] ?? FingerState(lastHeight: height, lastTimestamp: obs.timestamp)

            var previousHeight = state.lastHeight
            let dt = Float(obs.timestamp - state.lastTimestamp)
            if dt > 0.3 {
                // Tracking gap: forget motion history so a stale peak cannot fire a note.
                if let key = state.pressedKey {
                    release(key: key, fingerId: obs.id, events: &events)
                    state.pressedKey = nil
                }
                state.restartMotion()
                previousHeight = height
            } else if dt > 1e-4 {
                let instantaneous = (previousHeight - height) / dt
                state.downSpeed = max(state.downSpeed * 0.6, instantaneous)
            }
            state.lastHeight = height
            state.lastTimestamp = obs.timestamp

            if let key = state.pressedKey {
                state.heldLevel = min(state.heldLevel, height)

                // Small margin so jitter on a key border does not cut the note.
                let stillOnKey = key.contains(
                    u: obs.u, v: obs.v,
                    uMargin: keyboard.whiteKeyU * 0.25, vMargin: 0.08
                )
                // A clear lift releases at once; a marginal one must last two samples.
                let lift = height - state.heldLevel
                let above = lift > hysteresis
                let lifted = lift > hysteresis * 2.0 || (above && state.wasAboveRelease)
                state.wasAboveRelease = above

                if lifted || !stillOnKey {
                    release(key: key, fingerId: obs.id, events: &events)
                    state.pressedKey = nil
                    state.restartMotion()
                    state.recent.append((time: obs.timestamp, height: height))
                }
            } else {
                state.recent.append((time: obs.timestamp, height: min(height, previousHeight)))
                let oldest = obs.timestamp - strokeWindow
                while let first = state.recent.first, first.time < oldest {
                    state.recent.removeFirst()
                }
                var peak = height
                for sample in state.recent where sample.height > peak {
                    peak = sample.height
                }

                let inZone = height <= contactThreshold
                let confirmed = height <= contactThreshold - confirmDepth || state.wasInZone
                state.wasInZone = inZone

                if inZone, confirmed,
                   peak - height >= strokeDrop,
                   (obs.timestamp - state.lastPressTime) >= retriggerInterval,
                   let key = keyboard.keyAt(u: obs.u, v: obs.v) {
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
                    state.heldLevel = height
                    state.lastPressTime = obs.timestamp
                    state.restartMotion()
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

    /// Maps the speed of the falling reading (m/s) to a note velocity in [0.35, 1.0].
    private static func velocity(forDownSpeed speed: Float) -> Float {
        let ratio = (speed - 0.1) / 0.9
        return max(0.35, min(1.0, 0.35 + 0.65 * ratio))
    }
}
