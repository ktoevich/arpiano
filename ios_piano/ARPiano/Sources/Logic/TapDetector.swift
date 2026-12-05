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
/// The depth sensor is only accurate to several millimetres and its error differs from
/// finger to finger and from place to place, so a touch is not judged against one fixed
/// height. Instead every finger carries its own *touch level*: the height the sensor
/// reports while that finger is really down. It is learned while playing:
///
/// - it follows the lowest readings of the finger (a finger cannot go below the table);
/// - it follows the reading while the finger holds a key;
/// - a finger that comes down and stops slightly above the expected level teaches the
///   detector that this is where the table is for it (and plays the note).
///
/// The level may differ from the calibrated zero by at most `maxLevelOffset`, so a finger
/// hovering high above the keys can never redefine the table.
///
/// A note starts when a finger travels down by at least `hysteresis` and ends up within
/// `contactThreshold` of its touch level. It ends when the finger rises by `hysteresis`
/// above the height it was held at, slides off the key, or disappears from view.
/// Single noisy samples neither start nor end a note.
/// Fingers that are already resting on the surface when first seen never trigger.
public final class TapDetector {
    public var keyboard: PianoKeyboardModel

    /// Height (m) above a finger's touch level below which it counts as touching.
    public var contactThreshold: Float
    /// Height (m) a finger has to travel down to press and up to release.
    public var hysteresis: Float
    /// Nominal release height for a finger whose touch level is the calibrated zero.
    public var releaseThreshold: Float { contactThreshold + hysteresis }

    /// How far (m) a finger's learned touch level may differ from the calibrated zero.
    public var maxLevelOffset: Float = 0.006
    /// A finger that stays this still (m) for `dwellTime` after a downstroke has landed.
    public var stillTolerance: Float = 0.003
    public var dwellTime: TimeInterval = 0.09
    /// How far (m) above the touch zone a finger may stop and still be taken as landed.
    public var dwellMargin: Float = 0.004
    /// Speed (m/s) at which a learned touch level drifts back to the calibrated zero.
    public var levelRelaxSpeed: Float = 0.0005
    /// Time constant (s) with which the touch level follows a finger holding a key.
    public var levelAdaptTime: Float = 0.25

    /// Minimum time between two presses of the same finger.
    public var retriggerInterval: TimeInterval = 0.06
    /// How long a finger may be missing from the camera before its note is released.
    public var lostFingerGrace: TimeInterval = 0.12

    private struct FingerState {
        var pressedKey: PianoKey?
        /// Lowest height seen while holding the current key.
        var heldLevel: Float = 0.0
        /// Learned height reading of this finger when it is on the surface.
        var touchLevel: Float = 0.0
        var peakHeight: Float
        var lastHeight: Float
        var lastTimestamp: TimeInterval
        var wasInZone = false
        var wasAboveRelease = false
        var stillAnchor: Float
        var stillStart: TimeInterval
        var downSpeed: Float = 0.0
        var lastPressTime: TimeInterval = -10.0

        mutating func restartMotion(height: Float, timestamp: TimeInterval) {
            peakHeight = height
            downSpeed = 0.0
            wasInZone = false
            wasAboveRelease = false
            stillAnchor = height
            stillStart = timestamp
        }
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

    /// Learned touch level (m, relative to the calibrated zero) of a tracked finger.
    public func touchLevel(for fingerId: String) -> Float? {
        return fingers[fingerId]?.touchLevel
    }

    public func update(observations: [FingerObservation], timestamp: TimeInterval) -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        var seen = Set<String>()

        for obs in observations {
            seen.insert(obs.id)
            let height = obs.height

            var state = fingers[obs.id] ?? FingerState(
                peakHeight: height,
                lastHeight: height,
                lastTimestamp: obs.timestamp,
                stillAnchor: height,
                stillStart: obs.timestamp
            )

            var previousHeight = state.lastHeight
            var dt = Float(obs.timestamp - state.lastTimestamp)
            if dt > 0.3 {
                // Tracking gap: forget motion history so a stale peak cannot fire a note.
                if let key = state.pressedKey {
                    release(key: key, fingerId: obs.id, events: &events)
                    state.pressedKey = nil
                }
                state.restartMotion(height: height, timestamp: obs.timestamp)
                previousHeight = height
                dt = 0.0
            } else if dt > 1e-4 {
                let instantaneous = (previousHeight - height) / dt
                state.downSpeed = max(state.downSpeed * 0.6, instantaneous)
            } else {
                dt = 0.0
            }
            state.lastHeight = height
            state.lastTimestamp = obs.timestamp

            if abs(height - state.stillAnchor) > stillTolerance {
                state.stillAnchor = height
                state.stillStart = obs.timestamp
            }

            if let key = state.pressedKey {
                state.heldLevel = min(state.heldLevel, height)
                // A held finger is on the table by definition: learn what the sensor reads
                // (but not from the first samples of the finger leaving the key).
                if height - state.heldLevel <= hysteresis * 0.5 {
                    let blend = min(1.0, dt / max(levelAdaptTime, 1e-3))
                    state.touchLevel = clampLevel(state.touchLevel + (height - state.touchLevel) * blend)
                }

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
                    state.restartMotion(height: height, timestamp: obs.timestamp)
                }
            } else {
                // Two-sample extremes, so one noisy reading cannot move the peak or the level.
                state.peakHeight = max(state.peakHeight, min(height, previousHeight))
                let low = max(height, previousHeight)
                if low < state.touchLevel {
                    state.touchLevel = clampLevel(low)
                } else if state.touchLevel < 0.0 {
                    state.touchLevel = min(0.0, state.touchLevel + levelRelaxSpeed * dt)
                } else {
                    state.touchLevel = max(0.0, state.touchLevel - levelRelaxSpeed * dt)
                }

                let travelled = state.peakHeight - height >= hysteresis
                let inZone = height <= state.touchLevel + contactThreshold
                var landed = false
                var strokeEnded = false

                if inZone {
                    // Deep in the zone fires at once; near its top needs a second sample.
                    let deep = height <= state.touchLevel + contactThreshold * 0.5
                    if deep || state.wasInZone {
                        landed = travelled
                        strokeEnded = true
                    }
                } else if travelled,
                          height <= state.touchLevel + contactThreshold + dwellMargin,
                          obs.timestamp - state.stillStart >= dwellTime {
                    // Came down and stopped a little above the expected level:
                    // this is where the sensor sees the table for this finger.
                    state.touchLevel = clampLevel(height - contactThreshold * 0.5)
                    landed = true
                    strokeEnded = true
                }
                state.wasInZone = inZone

                if landed,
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
                    state.wasAboveRelease = false
                    state.lastPressTime = obs.timestamp
                }
                if strokeEnded {
                    // The downstroke is consumed whether or not it produced a note.
                    state.peakHeight = height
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

    private func clampLevel(_ level: Float) -> Float {
        return max(-maxLevelOffset, min(maxLevelOffset, level))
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
