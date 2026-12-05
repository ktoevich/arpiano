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
    //
    // Heights are depth readings at the fingertip relative to the surface, in mm:
    // about +10…+40 while hovering, about −5…−20 while the finger is down.

    private func makeDetector() -> (TapDetector, PianoKey) {
        let model = PianoKeyboardModel(preset: .keys25)
        let detector = TapDetector(keyboard: model, contactThreshold: -0.003, hysteresis: 0.007)
        return (detector, model.keysByName["C4"]!)
    }

    private func observe(_ detector: TapDetector, _ id: String, key: PianoKey,
                         height: Float, at time: TimeInterval) -> [PianoTapEvent] {
        let obs = FingerObservation(id: id, u: key.centerU, v: 0.8, height: height, timestamp: time)
        return detector.update(observations: [obs], timestamp: time)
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

    private func count(_ events: [PianoTapEvent], _ type: PianoTapEvent.EventType) -> Int {
        return events.filter { $0.type == type }.count
    }

    func testTapProducesNoteOnAndOff() {
        let (detector, c4) = makeDetector()

        XCTAssertTrue(play(detector, key: c4, heightsMM: [20, 18]).isEmpty)

        let down = play(detector, key: c4, heightsMM: [-12], from: 2.0 / 30.0)
        XCTAssertEqual(down.count, 1)
        XCTAssertTrue(down.contains { $0.type == .noteOn && $0.key.name == "C4" })
        XCTAssertTrue(detector.activeNotes.contains("C4"))
        XCTAssertTrue(detector.pressedFingerIds.contains("f1"))

        // Holding the key produces nothing.
        XCTAssertTrue(play(detector, key: c4, heightsMM: [-13, -12], from: 3.0 / 30.0).isEmpty)

        let up = play(detector, key: c4, heightsMM: [15], from: 5.0 / 30.0)
        XCTAssertTrue(up.contains { $0.type == .noteOff && $0.key.name == "C4" })
        XCTAssertFalse(detector.activeNotes.contains("C4"))
    }

    func testFingerAlreadyDownNeverTriggers() {
        let (detector, c4) = makeDetector()
        let events = play(detector, key: c4, heightsMM: [-12, -13, -11, -12, -14, -12])
        XCTAssertTrue(events.isEmpty)
    }

    func testHoveringFingerNeverTriggers() {
        let (detector, c4) = makeDetector()
        // High hover with strong sensor noise.
        XCTAssertTrue(play(detector, key: c4, heightsMM: [20, 26, 15, 24, 31, 17, 22, 14, 25, 20]).isEmpty)
        // Low hover just above the surface.
        XCTAssertTrue(play(detector, key: c4, heightsMM: [12, 5, 2, 1, 2, 0, 1, 2, -1, 1],
                           from: 10.0 / 30.0).isEmpty)
    }

    func testSingleNoisySampleDoesNotStartANote() {
        let (detector, c4) = makeDetector()
        // One reading dips just under the threshold and comes straight back.
        let events = play(detector, key: c4, heightsMM: [20, 21, 19, -5, 20, 21, 19, 20])
        XCTAssertTrue(events.isEmpty)
    }

    func testSingleNoisySampleDoesNotCutAHeldNote() {
        let (detector, c4) = makeDetector()
        let events = play(detector, key: c4, heightsMM: [20, -12, -13, -4, -12, -13, -12])
        XCTAssertEqual(count(events, .noteOn), 1)
        XCTAssertEqual(count(events, .noteOff), 0)
        XCTAssertTrue(detector.activeNotes.contains("C4"))
    }

    func testShallowTapNeedsTwoSamples() {
        let (detector, c4) = makeDetector()
        let events = play(detector, key: c4, heightsMM: [15, 14, -5, -6])
        XCTAssertEqual(count(events, .noteOn), 1)
    }

    func testRepressAfterPartialLift() {
        let (detector, c4) = makeDetector()
        // Down, lifted only a little (still close to the surface), down again.
        let events = play(detector, key: c4, heightsMM: [20, -15, -15, 2, 2, 2, -15, -15])
        XCTAssertEqual(count(events, .noteOn), 2)
        XCTAssertEqual(count(events, .noteOff), 1)
        XCTAssertTrue(detector.activeNotes.contains("C4"))
    }

    func testOldDescentDoesNotCountAsAStroke() {
        let (detector, c4) = makeDetector()
        // Came down a second ago and has been creeping lower ever since.
        var heights: [Float] = [20, 10, 2]
        heights += [Float](repeating: 1, count: 30)
        heights += [0, -1, -2, -3, -4, -4]
        XCTAssertTrue(play(detector, key: c4, heightsMM: heights).isEmpty)
    }

    func testHardTapIsLouderThanSoftTap() {
        let (hard, c4) = makeDetector()
        let hardEvents = play(hard, key: c4, heightsMM: [20, -15])

        let (soft, _) = makeDetector()
        let softEvents = play(soft, key: c4, heightsMM: [10, 6, 2, -2, -5, -8])

        guard let hardVelocity = hardEvents.first?.velocity,
              let softVelocity = softEvents.first?.velocity else {
            XCTFail("Both taps should produce a note")
            return
        }
        XCTAssertGreaterThan(hardVelocity, softVelocity)
    }

    func testTwoFingersOnOneKeyShareTheNote() {
        let (detector, c4) = makeDetector()
        func both(_ h1: Float, _ h2: Float, _ time: TimeInterval) -> [PianoTapEvent] {
            return detector.update(observations: [
                FingerObservation(id: "f1", u: c4.centerU, v: 0.8, height: h1, timestamp: time),
                FingerObservation(id: "f2", u: c4.centerU, v: 0.7, height: h2, timestamp: time)
            ], timestamp: time)
        }

        _ = both(0.02, 0.02, 0.000)
        XCTAssertEqual(count(both(-0.012, -0.012, 0.016), .noteOn), 1)
        // One finger leaves: the note keeps sounding.
        XCTAssertTrue(both(0.02, -0.012, 0.033).isEmpty)
        // Both gone: note off.
        XCTAssertEqual(count(both(0.02, 0.02, 0.050), .noteOff), 1)
    }

    func testLostFingerReleasesAfterGrace() {
        let (detector, c4) = makeDetector()
        _ = observe(detector, "f1", key: c4, height: 0.02, at: 0.000)
        XCTAssertEqual(observe(detector, "f1", key: c4, height: -0.012, at: 0.016).count, 1)

        // Missing for one frame: still held.
        XCTAssertTrue(detector.update(observations: [], timestamp: 0.033).isEmpty)
        // Missing for longer than the grace period: released.
        let events = detector.update(observations: [], timestamp: 0.300)
        XCTAssertTrue(events.contains { $0.type == .noteOff && $0.key.name == "C4" })
        XCTAssertTrue(detector.activeNotes.isEmpty)
    }

    func testReleaseAllStopsEverything() {
        let (detector, c4) = makeDetector()
        _ = observe(detector, "f1", key: c4, height: 0.02, at: 0.000)
        _ = observe(detector, "f1", key: c4, height: -0.012, at: 0.016)

        let events = detector.releaseAll()
        XCTAssertEqual(count(events, .noteOff), 1)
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
