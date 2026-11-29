import Foundation

public struct MelodyGuideSong: Identifiable {
    public let id: String
    public let title: String
    public let notes: [String]
}

public final class MelodyTrainerModel: ObservableObject {
    public static let availableSongs: [MelodyGuideSong] = [
        MelodyGuideSong(id: "c_scale", title: "C Major Scale", notes: ["C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5"]),
        MelodyGuideSong(id: "ode_to_joy", title: "Ode to Joy", notes: ["E4", "E4", "F4", "G4", "G4", "F4", "E4", "D4", "C4", "C4", "D4", "E4", "E4", "D4", "D4"]),
        MelodyGuideSong(id: "twinkle", title: "Twinkle Star", notes: ["C4", "C4", "G4", "G4", "A4", "A4", "G4", "F4", "F4", "E4", "E4", "D4", "D4", "C4"])
    ]
    
    @Published public var isEnabled: Bool = false
    @Published public var selectedSongIndex: Int = 0
    @Published public var currentStepIndex: Int = 0
    
    public var currentSong: MelodyGuideSong {
        Self.availableSongs[selectedSongIndex]
    }
    
    public var targetNote: String? {
        guard isEnabled else { return nil }
        let notes = currentSong.notes
        return notes[currentStepIndex % notes.count]
    }
    
    public func onNotePlayed(_ noteName: String) -> Bool {
        guard isEnabled, let target = targetNote else { return false }
        if noteName == target {
            currentStepIndex = (currentStepIndex + 1) % currentSong.notes.count
            return true
        }
        return false
    }
    
    public func nextSong() {
        selectedSongIndex = (selectedSongIndex + 1) % Self.availableSongs.count
        currentStepIndex = 0
    }
}
