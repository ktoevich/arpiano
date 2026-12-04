import Foundation

public struct MelodyGuideSong: Identifiable {
    public let id: String
    public let title: String
    public let notes: [String]
}

/// Step-by-step melody guide: highlights the next note and advances when it is played.
/// A value type, so storing it in a `@Published` property publishes every change.
public struct MelodyTrainer {
    public static let availableSongs: [MelodyGuideSong] = [
        MelodyGuideSong(id: "c_scale", title: "Гамма до мажор",
                        notes: ["C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5"]),
        MelodyGuideSong(id: "ode_to_joy", title: "Ода к радости",
                        notes: ["E4", "E4", "F4", "G4", "G4", "F4", "E4", "D4",
                                "C4", "C4", "D4", "E4", "E4", "D4", "D4"]),
        MelodyGuideSong(id: "twinkle", title: "Twinkle, Twinkle",
                        notes: ["C4", "C4", "G4", "G4", "A4", "A4", "G4",
                                "F4", "F4", "E4", "E4", "D4", "D4", "C4"]),
        MelodyGuideSong(id: "happy_birthday", title: "Happy Birthday",
                        notes: ["G4", "G4", "A4", "G4", "C5", "B4",
                                "G4", "G4", "A4", "G4", "D5", "C5",
                                "G4", "G4", "G5", "E5", "C5", "B4", "A4",
                                "F5", "F5", "E5", "C5", "D5", "C5"])
    ]

    public var isEnabled: Bool = false {
        didSet { if isEnabled != oldValue { currentStepIndex = 0 } }
    }

    public var selectedSongIndex: Int = 0 {
        didSet { if selectedSongIndex != oldValue { currentStepIndex = 0 } }
    }

    public private(set) var currentStepIndex: Int = 0

    public init() {}

    public var currentSong: MelodyGuideSong {
        let songs = Self.availableSongs
        return songs[min(max(0, selectedSongIndex), songs.count - 1)]
    }

    public var targetNote: String? {
        guard isEnabled else { return nil }
        let notes = currentSong.notes
        return notes[currentStepIndex % notes.count]
    }

    public var progressText: String {
        return "\(currentStepIndex + 1)/\(currentSong.notes.count)"
    }

    /// Returns true (and advances) when the played note is the expected one.
    public mutating func onNotePlayed(_ noteName: String) -> Bool {
        guard let target = targetNote, noteName == target else { return false }
        currentStepIndex = (currentStepIndex + 1) % currentSong.notes.count
        return true
    }

    public mutating func nextSong() {
        selectedSongIndex = (selectedSongIndex + 1) % Self.availableSongs.count
    }
}
