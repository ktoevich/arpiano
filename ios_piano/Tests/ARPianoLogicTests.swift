import XCTest
@testable import ARPianoLogic

final class ARPianoLogicTests: XCTestCase {
    
    func testKeyboardModelGeneration() {
        let model = PianoKeyboardModel(startOctave: 4, numOctaves: 2)
        XCTAssertEqual(model.whiteKeys.count, 14)
        XCTAssertEqual(model.blackKeys.count, 10)
        XCTAssertEqual(model.allKeys.count, 24)
        
        XCTAssertEqual(model.whiteKeys.first?.name, "C4")
        XCTAssertEqual(model.whiteKeys.last?.name, "B5")
        
        let a4 = model.keysByName["A4"]
        XCTAssertNotNil(a4)
        XCTAssertEqual(a4?.frequency ?? 0.0, 440.0, accuracy: 0.1)
    }
    
    func testHitTesting() {
        let model = PianoKeyboardModel(startOctave: 4, numOctaves: 2)
        guard let c4 = model.keysByName["C4"], let cs4 = model.keysByName["C#4"] else {
            XCTFail("Keys not found")
            return
        }
        
        // Bottom of C4 (white key area)
        let hitC4 = model.keyAt(u: c4.centerU, v: 0.85)
        XCTAssertEqual(hitC4?.name, "C4")
        
        // C#4 key area (black key sits on top)
        let hitCs4 = model.keyAt(u: cs4.centerU, v: cs4.centerV)
        XCTAssertEqual(hitCs4?.name, "C#4")
        
        // Out of bounds
        XCTAssertNil(model.keyAt(u: -0.1, v: 0.5))
        XCTAssertNil(model.keyAt(u: 1.2, v: 0.5))
    }
    
    func testTapDetectorMechanics() {
        let model = PianoKeyboardModel(startOctave: 4, numOctaves: 1)
        let detector = TapDetector(keyboard: model, sensitivity: 0.7, cooldown: 0.05)
        
        guard let c4 = model.keysByName["C4"] else {
            XCTFail("C4 missing")
            return
        }
        let u = c4.centerU
        
        // 1. Initial touch point above surface
        _ = detector.update(fingersUV: [("Finger1", u, 0.4, 1.0)])
        
        // 2. Fast downward stroke along key length
        _ = detector.update(fingersUV: [("Finger1", u, 0.8, 1.04)])
        
        // 3. Deceleration / landing on table
        let events = detector.update(fingersUV: [("Finger1", u, 0.81, 1.08)])
        
        XCTAssertTrue(events.contains { $0.type == .noteOn && $0.key.name == "C4" })
        XCTAssertTrue(detector.activeNotes.contains("C4"))
        
        // 4. Lift up -> note off
        let releaseEvents = detector.update(fingersUV: [("Finger1", u, 0.65, 1.15)])
        XCTAssertTrue(releaseEvents.contains { $0.type == .noteOff && $0.key.name == "C4" })
        XCTAssertFalse(detector.activeNotes.contains("C4"))
    }
    
    func testMelodyTrainer() {
        let trainer = MelodyTrainerModel()
        XCTAssertNil(trainer.targetNote)
        
        trainer.isEnabled = true
        XCTAssertEqual(trainer.targetNote, "C4")
        
        // Wrong note
        XCTAssertFalse(trainer.onNotePlayed("E4"))
        XCTAssertEqual(trainer.targetNote, "C4")
        
        // Correct note
        XCTAssertTrue(trainer.onNotePlayed("C4"))
        XCTAssertEqual(trainer.targetNote, "D4")
    }
}
