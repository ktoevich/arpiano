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

public final class PianoKeyboardModel {
    public static let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    
    public let startOctave: Int
    public let numOctaves: Int
    
    public private(set) var whiteKeys: [PianoKey] = []
    public private(set) var blackKeys: [PianoKey] = []
    public private(set) var allKeys: [PianoKey] = []
    public private(set) var keysByName: [String: PianoKey] = [:]
    
    // Semitone -> (local white offset, ergonomic visual shift)
    private static let blackKeySpecs: [Int: (Int, Float)] = [
        1: (0, -0.08),  // C#
        3: (1, 0.08),   // D#
        6: (3, -0.10),  // F#
        8: (4, 0.00),   // G#
        10: (5, 0.10)   // A#
    ]
    
    public init(startOctave: Int = 4, numOctaves: Int = 2) {
        self.startOctave = startOctave
        self.numOctaves = max(1, min(4, numOctaves))
        buildKeys()
    }
    
    private func buildKeys() {
        let totalWhites = 7 * numOctaves
        let whiteW = 1.0 / Float(totalWhites)
        let blackW = whiteW * 0.58
        let blackH: Float = 0.62
        
        var currentWhiteIdx = 0
        
        for octOffset in 0..<numOctaves {
            let octave = startOctave + octOffset
            let baseMidi = (octave + 1) * 12
            
            for semitone in 0..<12 {
                let midi = baseMidi + semitone
                let name = "\(Self.noteNames[semitone])\(octave)"
                let freq = 440.0 * pow(2.0, Float(midi - 69) / 12.0)
                
                if let (whiteOffset, shift) = Self.blackKeySpecs[semitone] {
                    let boundaryU = Float(octOffset * 7 + whiteOffset + 1) * whiteW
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
                } else {
                    let u0 = Float(currentWhiteIdx) * whiteW
                    let u1 = Float(currentWhiteIdx + 1) * whiteW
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
        }
        allKeys = whiteKeys + blackKeys
    }
    
    /// Finds topmost key at normalized (u, v) in [0, 1]
    public func keyAt(u: Float, v: Float) -> PianoKey? {
        guard u >= 0.0 && u <= 1.0 && v >= 0.0 && v <= 1.0 else { return nil }
        
        // Black keys are layered above white keys
        for key in blackKeys {
            if key.contains(u: u, v: v) { return key }
        }
        for key in whiteKeys {
            if key.contains(u: u, v: v) { return key }
        }
        return nil
    }
}
