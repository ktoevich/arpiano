import Foundation

/// Mathematical and musical representation of a piano key.
public struct PianoKey: Identifiable, Hashable {
    public let id: String
    public let midiNote: Int
    public let name: String
    public let frequency: Float
    public let isBlack: Bool

    /// Normalized coordinates in keyboard local space [0, 1].
    /// u runs left → right (low → high notes), v runs from the far edge (0) to the player edge (1).
    public let u0: Float
    public let v0: Float
    public let u1: Float
    public let v1: Float

    public var centerU: Float { (u0 + u1) * 0.5 }
    public var centerV: Float { (v0 + v1) * 0.5 }

    public func contains(u: Float, v: Float, uMargin: Float = 0, vMargin: Float = 0) -> Bool {
        return u >= u0 - uMargin && u <= u1 + uMargin && v >= v0 - vMargin && v <= v1 + vMargin
    }
}

public enum KeyboardLayoutPreset: String, CaseIterable, Identifiable {
    case keys25
    case keys49
    case keys61
    case full88

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .keys25: return "25 клавиш (2 октавы)"
        case .keys49: return "49 клавиш (4 октавы)"
        case .keys61: return "61 клавиша (5 октав)"
        case .full88: return "88 клавиш (полная)"
        }
    }

    public var shortTitle: String {
        switch self {
        case .keys25: return "25"
        case .keys49: return "49"
        case .keys61: return "61"
        case .full88: return "88"
        }
    }

    /// Inclusive MIDI range.
    public var midiRange: ClosedRange<Int> {
        switch self {
        case .keys25: return 60...84   // C4 – C6
        case .keys49: return 48...96   // C3 – C7
        case .keys61: return 36...96   // C2 – C7
        case .full88: return 21...108  // A0 – C8
        }
    }
}

public final class PianoKeyboardModel {
    public static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    /// Real piano dimensions (meters) used at scale 1.0.
    public static let whiteKeyWidthMeters: Float = 0.0235
    public static let keyDepthMeters: Float = 0.145

    public let preset: KeyboardLayoutPreset
    public let startMidi: Int
    public let endMidi: Int

    public private(set) var whiteKeys: [PianoKey] = []
    public private(set) var blackKeys: [PianoKey] = []
    public private(set) var allKeys: [PianoKey] = []
    public private(set) var keysByName: [String: PianoKey] = [:]

    /// Width of one white key in normalized u units.
    public private(set) var whiteKeyU: Float = 1.0

    /// Physical width (meters) of the whole keyboard at scale 1.0.
    public var baseWidth: Float { Float(whiteKeys.count) * Self.whiteKeyWidthMeters }
    /// Physical key length (meters) at scale 1.0.
    public var baseDepth: Float { Self.keyDepthMeters }

    /// Horizontal shift of each black key relative to the boundary between its
    /// neighbouring white keys, in white-key widths (semitone → shift).
    private static let blackKeyShift: [Int: Float] = [
        1: -0.08,  // C#
        3: 0.08,   // D#
        6: -0.10,  // F#
        8: 0.00,   // G#
        10: 0.10   // A#
    ]

    public init(preset: KeyboardLayoutPreset = .keys25) {
        self.preset = preset
        self.startMidi = preset.midiRange.lowerBound
        self.endMidi = preset.midiRange.upperBound
        buildKeys()
    }

    public static func noteName(midi: Int) -> String {
        let semitone = ((midi % 12) + 12) % 12
        let octave = (midi / 12) - 1
        return "\(noteNames[semitone])\(octave)"
    }

    public static func frequency(midi: Int) -> Float {
        return 440.0 * Float(pow(2.0, Double(midi - 69) / 12.0))
    }

    private func buildKeys() {
        var totalWhites = 0
        for midi in startMidi...endMidi where Self.blackKeyShift[midi % 12] == nil {
            totalWhites += 1
        }

        let whiteW = 1.0 / Float(max(1, totalWhites))
        let blackW = whiteW * 0.58
        let blackLength: Float = 0.62
        whiteKeyU = whiteW

        var whiteIndex = 0
        var whiteCentres: [Int: Float] = [:] // midi → centre u

        for midi in startMidi...endMidi where Self.blackKeyShift[midi % 12] == nil {
            let name = Self.noteName(midi: midi)
            let u0 = Float(whiteIndex) * whiteW
            let u1 = Float(whiteIndex + 1) * whiteW
            whiteCentres[midi] = (u0 + u1) * 0.5

            let key = PianoKey(
                id: name,
                midiNote: midi,
                name: name,
                frequency: Self.frequency(midi: midi),
                isBlack: false,
                u0: u0, v0: 0.0, u1: u1, v1: 1.0
            )
            whiteKeys.append(key)
            keysByName[name] = key
            whiteIndex += 1
        }

        for midi in startMidi...endMidi {
            guard let shift = Self.blackKeyShift[midi % 12] else { continue }
            let name = Self.noteName(midi: midi)

            // A black key sits on the boundary between its two white neighbours.
            let boundaryU: Float
            if let prev = whiteCentres[midi - 1] {
                boundaryU = prev + whiteW * 0.5
            } else if let next = whiteCentres[midi + 1] {
                boundaryU = next - whiteW * 0.5
            } else {
                continue
            }
            let centerU = boundaryU + shift * whiteW

            let key = PianoKey(
                id: name,
                midiNote: midi,
                name: name,
                frequency: Self.frequency(midi: midi),
                isBlack: true,
                u0: max(0.0, centerU - blackW * 0.5),
                v0: 0.0,
                u1: min(1.0, centerU + blackW * 0.5),
                v1: blackLength
            )
            blackKeys.append(key)
            keysByName[name] = key
        }

        allKeys = (whiteKeys + blackKeys).sorted { $0.midiNote < $1.midiNote }
    }

    public func keyAt(u: Float, v: Float) -> PianoKey? {
        guard u >= 0.0 && u <= 1.0 && v >= 0.0 && v <= 1.0 else { return nil }

        // Black keys sit on top of the white keys, so they win.
        for key in blackKeys where key.contains(u: u, v: v) {
            return key
        }
        let index = min(whiteKeys.count - 1, max(0, Int(u / whiteKeyU)))
        return whiteKeys.isEmpty ? nil : whiteKeys[index]
    }
}
