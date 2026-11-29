import Foundation

/// Mathematical and musical representation of a piano key.
public struct PianoKey: Identifiable, Hashable {
    public let id: String
    public let midiNote: Int
    public let name: String
    public let frequency: Float
    public let isBlack: Bool
    
    /// Normalized coordinates in keyboard local space [0, 1]
    public let u0: Float
    public let v0: Float
    public let u1: Float
    public let v1: Float
    
    public var centerU: Float { (u0 + u1) * 0.5 }
    public var centerV: Float { (v0 + v1) * 0.5 }
    
    public func contains(u: Float, v: Float) -> Bool {
        return u >= u0 && u <= u1 && v >= v0 && v <= v1
    }
}

public enum KeyboardLayoutPreset: String, CaseIterable, Identifiable {
    case full88 = "88 Keys (Full Grand)"
    case keys61 = "61 Keys (Standard)"
    case keys49 = "49 Keys (4 Octaves)"
    case keys25 = "25 Keys (2 Octaves)"
    
    public var id: String { rawValue }
    
    public var defaultWidth: Float {
        switch self {
        case .full88: return 1.22 // ~1.2m standard full piano
        case .keys61: return 0.85 // ~85cm
        case .keys49: return 0.68 // ~68cm
        case .keys25: return 0.40 // ~40cm
        }
    }
}

public final class PianoKeyboardModel {
    public static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    
    public let preset: KeyboardLayoutPreset
    public let startMidi: Int
    public let endMidi: Int
    
    public private(set) var whiteKeys: [PianoKey] = []
    public private(set) var blackKeys: [PianoKey] = []
    public private(set) var allKeys: [PianoKey] = []
    public private(set) var keysByName: [String: PianoKey] = [:]
    
    // Semitone within octave (0=C, 1=C#, 2=D, 3=D#, 4=E, 5=F, 6=F#, 7=G, 8=G#, 9=A, 10=A#, 11=B)
    private static let blackKeySpecs: [Int: (Int, Float)] = [
        1: (0, -0.08),  // C#
        3: (1, 0.08),   // D#
        6: (3, -0.10),  // F#
        8: (4, 0.00),   // G#
        10: (5, 0.10)   // A#
    ]
    
    public init(preset: KeyboardLayoutPreset = .keys49) {
        self.preset = preset
        switch preset {
        case .full88:
            // Standard 88-key piano: A0 (MIDI 21) to C8 (MIDI 108)
            self.startMidi = 21
            self.endMidi = 108
        case .keys61:
            // 61-key keyboard: C2 (MIDI 36) to C7 (MIDI 96)
            self.startMidi = 36
            self.endMidi = 96
        case .keys49:
            // 49-key keyboard: C3 (MIDI 48) to C7 (MIDI 96)
            self.startMidi = 48
            self.endMidi = 96
        case .keys25:
            // 25-key compact: C4 (MIDI 60) to C6 (MIDI 84)
            self.startMidi = 60
            self.endMidi = 84
        }
        buildKeys()
    }
    
    private func buildKeys() {
        // First pass: count total white keys to calculate width
        var totalWhites = 0
        for midi in startMidi...endMidi {
            let semitone = midi % 12
            if Self.blackKeySpecs[semitone] == nil {
                totalWhites += 1
            }
        }
        
        let whiteW = 1.0 / Float(max(1, totalWhites))
        let blackW = whiteW * 0.58
        let blackH: Float = 0.62
        
        var currentWhiteIdx = 0
        var whiteKeyCentres: [Int: Float] = [:] // midi -> u center
        
        // Build white keys first
        for midi in startMidi...endMidi {
            let semitone = midi % 12
            let octave = (midi / 12) - 1
            let name = "\(Self.noteNames[semitone])\(octave)"
            let freq = 440.0 * pow(2.0, Float(midi - 69) / 12.0)
            
            if Self.blackKeySpecs[semitone] == nil {
                let u0 = Float(currentWhiteIdx) * whiteW
                let u1 = Float(currentWhiteIdx + 1) * whiteW
                let centerU = (u0 + u1) * 0.5
                whiteKeyCentres[midi] = centerU
                
                let key = PianoKey(
                    id: name,
                    midiNote: midi,
                    name: name,
                    frequency: freq,
                    isBlack: false,
                    u0: u0,
                    v0: 0.0,
                    u1: u1,
                    v1: 1.0
                )
                whiteKeys.append(key)
                keysByName[name] = key
                currentWhiteIdx += 1
            }
        }
        
        // Build black keys placed precisely between adjacent white keys
        for midi in startMidi...endMidi {
            let semitone = midi % 12
            let octave = (midi / 12) - 1
            let name = "\(Self.noteNames[semitone])\(octave)"
            let freq = 440.0 * pow(2.0, Float(midi - 69) / 12.0)
            
            if let (_, shift) = Self.blackKeySpecs[semitone] {
                // Find neighboring white keys
                let prevWhiteU = whiteKeyCentres[midi - 1] ?? 0.0
                let nextWhiteU = whiteKeyCentres[midi + 1] ?? (prevWhiteU + whiteW)
                let boundaryU = (prevWhiteU + nextWhiteU) * 0.5
                let centerU = boundaryU + shift * whiteW
                
                let key = PianoKey(
                    id: name,
                    midiNote: midi,
                    name: name,
                    frequency: freq,
                    isBlack: true,
                    u0: centerU - blackW * 0.5,
                    v0: 0.0,
                    u1: centerU + blackW * 0.5,
                    v1: blackH
                )
                blackKeys.append(key)
                keysByName[name] = key
            }
        }
        
        allKeys = whiteKeys + blackKeys
    }
    
    public func keyAt(u: Float, v: Float) -> PianoKey? {
        guard u >= 0.0 && u <= 1.0 && v >= 0.0 && v <= 1.0 else { return nil }
        
        // Black keys visually and physically sit on top of white keys
        for key in blackKeys {
            if key.contains(u: u, v: v) { return key }
        }
        for key in whiteKeys {
            if key.contains(u: u, v: v) { return key }
        }
        return nil
    }
}
