import XCTest
@testable import ARPianoLogic

final class ARPianoLogicTests: XCTestCase {

    // MARK: - Keyboard model

    func testKeyboardModelGeneration() {
        let model = PianoKeyboardModel(preset: .keys25)
        XCTAssertEqual(model.whiteKeys.count, 15)
        XCTAssertEqual(model.blackKeys.count, 10)
        XCTAssertEqual(model.allKeys.count, 25)

        XCTAssertEqual(model.whiteKeys.first?.name, "C4")
        XCTAssertEqual(model.whiteKeys.last?.name, "C6")
        XCTAssertEqual(model.keysByName["A4"]?.frequency ?? 0.0, 440.0, accuracy: 0.1)

        // Real key size: 15 white keys × 23.5 mm.
        XCTAssertEqual(model.baseWidth, 0.3525, accuracy: 0.0001)
    }

    func testAllPresetsHaveExpectedKeyCounts() {
        XCTAssertEqual(PianoKeyboardModel(preset: .keys49).allKeys.count, 49)
        XCTAssertEqual(PianoKeyboardModel(preset: .keys61).allKeys.count, 61)

        let full = PianoKeyboardModel(preset: .full88)
        XCTAssertEqual(full.allKeys.count, 88)
        XCTAssertEqual(full.whiteKeys.count, 52)
        XCTAssertEqual(full.whiteKeys.first?.name, "A0")
        XCTAssertEqual(full.whiteKeys.last?.name, "C8")
    }

    func testBlackKeysSitBetweenTheirWhiteNeighbours() {
        let model = PianoKeyboardModel(preset: .full88)
        for black in model.blackKeys {
            let lower = model.keysByName[PianoKeyboardModel.noteName(midi: black.midiNote - 1)]
            let upper = model.keysByName[PianoKeyboardModel.noteName(midi: black.midiNote + 1)]
            XCTAssertNotNil(lower)
            XCTAssertNotNil(upper)
            XCTAssertGreaterThan(black.centerU, lower?.centerU ?? 1.0, black.name)
            XCTAssertLessThan(black.centerU, upper?.centerU ?? 0.0, black.name)
        }
    }

    func testHitTesting() {
        let model = PianoKeyboardModel(preset: .keys25)
        guard let c4 = model.keysByName["C4"], let cs4 = model.keysByName["C#4"] else {
            XCTFail("Keys not found")
            return
        }

        // Player end of C4 (white-only area).
        XCTAssertEqual(model.keyAt(u: c4.centerU, v: 0.85)?.name, "C4")
        // Black key wins where it overlaps the white keys.
        XCTAssertEqual(model.keyAt(u: cs4.centerU, v: cs4.centerV)?.name, "C#4")
        // Below the black key the same u belongs to a white key.
        XCTAssertEqual(model.keyAt(u: cs4.centerU, v: 0.9)?.isBlack, false)
        // Last key at the very right edge.
        XCTAssertEqual(model.keyAt(u: 1.0, v: 0.9)?.name, "C6")

        XCTAssertNil(model.keyAt(u: -0.1, v: 0.5))
        XCTAssertNil(model.keyAt(u: 1.2, v: 0.5))
        XCTAssertNil(model.keyAt(u: 0.5, v: 1.1))
    }

    // MARK: - Tap detector

    private func makeDetector() -> (TapDetector, PianoKey) {
        let model = PianoKeyboardModel(preset: .keys25)
        let detector = TapDetector(keyboard: model, contactThreshold: 0.008, hysteresis: 0.007)
        return (detector, model.keysByName["C4"]!)
    }

    private func observe(_ detector: TapDetector, _ id: String, key: PianoKey,
                         height: Float, at time: TimeInterval) -> [PianoTapEvent] {
        let obs = FingerObservation(id: id, u: key.centerU, v: 0.8, height: height, timestamp: time)
        return detector.update(observations: [obs], timestamp: time)
    }

    func testTapProducesNoteOnAndOff() {
        let (detector, c4) = makeDetector()

        XCTAssertTrue(observe(detector, "f1", key: c4, height: 0.030, at: 0.000).isEmpty)
        XCTAssertTrue(observe(detector, "f1", key: c4, height: 0.018, at: 0.016).isEmpty)

        let down = observe(detector, "f1", key: c4, height: 0.003, at: 0.033)
        XCTAssertEqual(down.count, 1)
        XCTAssertTrue(down.contains { $0.type == .noteOn && $0.key.name == "C4" })
        XCTAssertTrue(detector.activeNotes.contains("C4"))
        XCTAssertTrue(detector.pressedFingerIds.contains("f1"))

        // Holding the key produces nothing.
        XCTAssertTrue(observe(detector, "f1", key: c4, height: 0.002, at: 0.050).isEmpty)
        XCTAssertTrue(observe(detector, "f1", key: c4, height: 0.004, at: 0.066).isEmpty)

        let up = observe(detector, "f1", key: c4, height: 0.022, at: 0.083)
        XCTAssertTrue(up.contains { $0.type == .noteOff && $0.key.name == "C4" })
        XCTAssertFalse(detector.activeNotes.contains("C4"))
    }

    func testRestingFingerNeverTriggers() {
        let (detector, c4) = makeDetector()
        // First seen already on the surface, with a little sensor noise.
        let heights: [Float] = [0.002, 0.004, 0.001, 0.003, 0.005, 0.002]
        for (index, height) in heights.enumerated() {
            let events = observe(detector, "f1", key: c4, height: height, at: Double(index) * 0.016)
            XCTAssertTrue(events.isEmpty)
        }
    }

    func testHoveringFingerNeverTriggers() {
        let (detector, c4) = makeDetector()
        for index in 0..<20 {
            let height: Float = 0.025 + (index % 2 == 0 ? 0.004 : -0.004)
            let events = observe(detector, "f1", key: c4, height: height, at: Double(index) * 0.016)
            XCTAssertTrue(events.isEmpty)
        }
    }

    func testHardTapIsLouderThanSoftTap() {
        let (hard, c4) = makeDetector()
        _ = observe(hard, "f1", key: c4, height: 0.040, at: 0.000)
        let hardEvents = observe(hard, "f1", key: c4, height: 0.002, at: 0.050)

        let (soft, _) = makeDetector()
        var softEvents: [PianoTapEvent] = []
        let softPath: [(Float, TimeInterval)] = [
            (0.020, 0.000), (0.016, 0.100), (0.012, 0.200), (0.006, 0.300), (0.005, 0.333)
        ]
        for (height, time) in softPath {
            softEvents += observe(soft, "f1", key: c4, height: height, at: time)
        }

        guard let hardVelocity = hardEvents.first?.velocity,
              let softVelocity = softEvents.first?.velocity else {
            XCTFail("Both taps should produce a note")
            return
        }
        XCTAssertGreaterThan(hardVelocity, softVelocity)
    }

    /// Feeds a height trace at 30 Hz and returns every event it produced.
    private func play(_ detector: TapDetector, key: PianoKey, heightsMM: [Float],
                      from start: TimeInterval = 0.0) -> [PianoTapEvent] {
        var events: [PianoTapEvent] = []
        for (index, mm) in heightsMM.enumerated() {
            events += observe(detector, "f1", key: key, height: mm / 1000.0,
                              at: start + Double(index) / 30.0)
        }
        return events
    }

    func testSingleNoisySampleDoesNotStartANote() {
        let (detector, c4) = makeDetector()
        // Hovering at ~20 mm with one reading that dips to the top of the touch zone.
        let events = play(detector, key: c4, heightsMM: [20, 21, 19, 7, 20, 21, 19, 20])
        XCTAssertTrue(events.isEmpty)
    }

    func testSingleNoisySampleDoesNotCutAHeldNote() {
        let (detector, c4) = makeDetector()
        let events = play(detector, key: c4, heightsMM: [25, 2, 1, 2, 11, 2, 1, 3, 2])
        XCTAssertEqual(events.filter { $0.type == .noteOn }.count, 1)
        XCTAssertTrue(events.filter { $0.type == .noteOff }.isEmpty)
        XCTAssertTrue(detector.activeNotes.contains("C4"))
    }

    func testFingerThatReadsHighOnTheTableIsLearned() {
        let (detector, c4) = makeDetector()
        // The sensor shows this finger at ~11 mm while it is actually on the table.
        let first = play(detector, key: c4, heightsMM: [30, 20, 11, 11, 10, 11, 11, 11])
        XCTAssertEqual(first.filter { $0.type == .noteOn }.count, 1, "landing by standing still")
        XCTAssertGreaterThan(detector.touchLevel(for: "f1") ?? 0.0, 0.003)

        let lift = play(detector, key: c4, heightsMM: [20, 30, 30], from: 8.0 / 30.0)
        XCTAssertEqual(lift.filter { $0.type == .noteOff }.count, 1)

        // Now that the level is known, the next tap sounds as soon as two samples
        // reach it, without waiting for the finger to settle.
        let second = play(detector, key: c4, heightsMM: [30, 11, 11], from: 11.0 / 30.0)
        XCTAssertEqual(second.filter { $0.type == .noteOn }.count, 1)
    }

    func testFingerThatReadsLowOnTheTableNeedsToComeAllTheWayDown() {
        let (detector, c4) = makeDetector()
        // The sensor shows this finger at about −5 mm while it rests on the table.
        _ = play(detector, key: c4, heightsMM: [-5, -4, -5, -6, -5, -5])
        XCTAssertLessThan(detector.touchLevel(for: "f1") ?? 0.0, -0.003)

        // Lifted, then lowered to a hover that a fixed 8 mm threshold would call a touch.
        let hover = play(detector, key: c4, heightsMM: [15, 20, 20, 12, 8, 9, 8, 9, 8], from: 6.0 / 30.0)
        XCTAssertTrue(hover.isEmpty)

        // Really coming down still plays.
        let tap = play(detector, key: c4, heightsMM: [15, 20, -4, -5], from: 15.0 / 30.0)
        XCTAssertEqual(tap.filter { $0.type == .noteOn }.count, 1)
    }

    func testHighHoverIsNeverLearnedAsTheTable() {
        let (detector, c4) = makeDetector()
        // Comes down from 40 mm and stays perfectly still at 18 mm.
        let events = play(detector, key: c4, heightsMM: [40, 30, 18, 18, 18, 18, 18, 18, 18, 18])
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(detector.touchLevel(for: "f1") ?? 1.0, 0.0, accuracy: 0.0001)
    }

    func testTwoFingersOnOneKeyShareTheNote() {
        let (detector, c4) = makeDetector()
        func both(_ h1: Float, _ h2: Float, _ time: TimeInterval) -> [PianoTapEvent] {
            return detector.update(observations: [
                FingerObservation(id: "f1", u: c4.centerU, v: 0.8, height: h1, timestamp: time),
                FingerObservation(id: "f2", u: c4.centerU, v: 0.7, height: h2, timestamp: time)
            ], timestamp: time)
        }

        _ = both(0.03, 0.03, 0.000)
        XCTAssertEqual(both(0.002, 0.002, 0.016).filter { $0.type == .noteOn }.count, 1)
        // One finger leaves: the note keeps sounding.
        XCTAssertTrue(both(0.03, 0.002, 0.033).isEmpty)
        // Both gone: note off.
        XCTAssertEqual(both(0.03, 0.03, 0.050).filter { $0.type == .noteOff }.count, 1)
    }

    func testLostFingerReleasesAfterGrace() {
        let (detector, c4) = makeDetector()
        _ = observe(detector, "f1", key: c4, height: 0.03, at: 0.000)
        XCTAssertEqual(observe(detector, "f1", key: c4, height: 0.002, at: 0.016).count, 1)

        // Missing for one frame: still held.
        XCTAssertTrue(detector.update(observations: [], timestamp: 0.033).isEmpty)
        // Missing for longer than the grace period: released.
        let events = detector.update(observations: [], timestamp: 0.300)
        XCTAssertTrue(events.contains { $0.type == .noteOff && $0.key.name == "C4" })
        XCTAssertTrue(detector.activeNotes.isEmpty)
    }

    func testReleaseAllStopsEverything() {
        let (detector, c4) = makeDetector()
        _ = observe(detector, "f1", key: c4, height: 0.03, at: 0.000)
        _ = observe(detector, "f1", key: c4, height: 0.002, at: 0.016)

        let events = detector.releaseAll()
        XCTAssertEqual(events.filter { $0.type == .noteOff }.count, 1)
        XCTAssertTrue(detector.activeNotes.isEmpty)
        XCTAssertTrue(detector.pressedFingerIds.isEmpty)
    }

    // MARK: - Melody trainer

    func testMelodyTrainer() {
        var trainer = MelodyTrainer()
        XCTAssertNil(trainer.targetNote)

        trainer.isEnabled = true
        XCTAssertEqual(trainer.targetNote, "C4")

        XCTAssertFalse(trainer.onNotePlayed("E4"))
        XCTAssertEqual(trainer.targetNote, "C4")

        XCTAssertTrue(trainer.onNotePlayed("C4"))
        XCTAssertEqual(trainer.targetNote, "D4")

        // Switching songs starts from the first note.
        trainer.selectedSongIndex = 1
        XCTAssertEqual(trainer.targetNote, "E4")
    }

    func testEverySongIsPlayableOnTheSmallestKeyboard() {
        let model = PianoKeyboardModel(preset: .keys25)
        for song in MelodyTrainer.availableSongs {
            for note in song.notes {
                XCTAssertNotNil(model.keysByName[note], "\(song.title): \(note)")
            }
        }
    }
}
