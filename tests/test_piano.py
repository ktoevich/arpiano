"""Unit and integration tests for Virtual AR Piano."""

import numpy as np
import pytest

from piano_ar.audio_engine import AudioEngine, synthesize_note_pcm, TIMBRES
from piano_ar.keyboard import PianoKeyboard, midi_to_frequency, midi_to_note_name
from piano_ar.surface import SurfacePlane, _order_quad_corners
from piano_ar.tap_detector import FingerObservation, TapDetector
from piano_ar.trainer import MelodyTrainer


def test_keyboard_layout_geometry():
    # Test 2 octaves (C4 to B5)
    kb = PianoKeyboard(start_octave=4, num_octaves=2)
    assert len(kb.white_keys) == 14
    assert len(kb.black_keys) == 10
    assert len(kb.all_keys) == 24

    # Check key names
    assert kb.white_keys[0].name == "C4"
    assert kb.white_keys[6].name == "B4"
    assert kb.white_keys[7].name == "C5"
    assert kb.white_keys[-1].name == "B5"

    # Frequency checks
    assert pytest.approx(kb.keys_by_name["A4"].frequency, 0.01) == 440.0
    assert pytest.approx(kb.keys_by_name["C4"].frequency, 0.01) == 261.63

    # Normalized hit testing
    c4 = kb.keys_by_name["C4"]
    # Point near bottom of C4 (white key area, avoid black key)
    hit_c4 = kb.key_at((c4.u0 + c4.u1) * 0.5, 0.85)
    assert hit_c4 is not None
    assert hit_c4.name == "C4"

    # Point on C#4
    cs4 = kb.keys_by_name["C#4"]
    hit_cs4 = kb.key_at((cs4.u0 + cs4.u1) * 0.5, (cs4.v0 + cs4.v1) * 0.5)
    assert hit_cs4 is not None
    assert hit_cs4.name == "C#4"

    # Outside boundaries
    assert kb.key_at(-0.1, 0.5) is None
    assert kb.key_at(1.1, 0.5) is None
    assert kb.key_at(0.5, 1.2) is None


def test_surface_plane_transformations(tmp_path):
    corners = [(100.0, 100.0), (500.0, 100.0), (600.0, 400.0), (0.0, 400.0)]
    surface = SurfacePlane(corners)

    # Reorder check: corners should be TL, TR, BR, BL
    assert len(surface.corners) == 4

    # (0, 0) in UV should map back to top-left corner
    px_tl = surface.uv_to_pixel(0.0, 0.0)
    assert pytest.approx(px_tl[0], abs=1.0) == surface.corners[0][0]
    assert pytest.approx(px_tl[1], abs=1.0) == surface.corners[0][1]

    # (1, 1) in UV should map back to bottom-right corner
    px_br = surface.uv_to_pixel(1.0, 1.0)
    assert pytest.approx(px_br[0], abs=1.0) == surface.corners[2][0]
    assert pytest.approx(px_br[1], abs=1.0) == surface.corners[2][1]

    # Inverse mapping roundtrip
    test_u, test_v = 0.35, 0.72
    px, py = surface.uv_to_pixel(test_u, test_v)
    u_rec, v_rec = surface.pixel_to_uv(px, py)
    assert pytest.approx(u_rec, abs=1e-3) == test_u
    assert pytest.approx(v_rec, abs=1e-3) == test_v

    # Save and load persistence
    calib_file = tmp_path / "test_calib.json"
    surface.save(calib_file)
    assert calib_file.exists()

    new_surf = SurfacePlane()
    loaded = new_surf.load(calib_file)
    assert loaded is True
    assert pytest.approx(new_surf.corners[0][0], 0.1) == surface.corners[0][0]


def test_audio_synthesis_and_engine():
    # Test PCM generator for all timbres
    for timbre in TIMBRES:
        pcm = synthesize_note_pcm(440.0, timbre=timbre, duration=0.1, sample_rate=44100)
        assert pcm.shape == (4410, 2)
        assert pcm.dtype == np.int16
        assert np.max(np.abs(pcm)) > 0

    # Test AudioEngine in headless mode (uses dummy SDL audio driver)
    engine = AudioEngine(
        midi_range=(60, 72),
        timbre="piano",
        headless=True,
    )
    assert engine.enabled is True
    assert engine.timbre == "piano"

    # Trigger note on/off
    assert engine.note_on("C4", velocity=0.8) is True
    engine.note_off("C4")

    # Timbre cycle
    assert engine.cycle_timbre() == "epiano"
    assert engine.cycle_timbre() == "synth"
    assert engine.cycle_timbre() == "piano"

    engine.close()


def test_tap_detector_mechanics():
    kb = PianoKeyboard(start_octave=4, num_octaves=1)
    corners = [(0.0, 0.0), (1000.0, 0.0), (1000.0, 500.0), (0.0, 500.0)]
    surface = SurfacePlane(corners)
    detector = TapDetector(keyboard=kb, surface=surface, sensitivity=0.6, cooldown_s=0.05)

    c4 = kb.keys_by_name["C4"]
    c4_center_u = (c4.u0 + c4.u1) * 0.5
    # Pixel coordinates inside C4
    c4_x, c4_y = surface.uv_to_pixel(c4_center_u, 0.8)

    # 1. Hover above (small velocity) -> NO note_on
    obs1 = [FingerObservation("Right:8", "Right", 8, c4_x, c4_y - 40, timestamp=1.00)]
    events1 = detector.update(obs1, timestamp=1.00)
    assert len(events1) == 0
    assert "C4" not in detector.active_notes

    # 2. Fast downward movement (strike)
    obs2 = [FingerObservation("Right:8", "Right", 8, c4_x, c4_y, timestamp=1.04)]
    # 40px in 0.04s = 1000px/s (height is 500px, so 2.0 heights/s > strike threshold)
    detector.update(obs2, timestamp=1.04)

    # 3. Deceleration / landing on table
    obs3 = [FingerObservation("Right:8", "Right", 8, c4_x, c4_y + 2, timestamp=1.07)]
    events3 = detector.update(obs3, timestamp=1.07)

    assert len(events3) == 1
    assert events3[0].event_type == "note_on"
    assert events3[0].note_name == "C4"
    assert "C4" in detector.active_notes

    # 4. Finger stays still on key -> note continues to hold without duplicate note_on
    obs4 = [FingerObservation("Right:8", "Right", 8, c4_x, c4_y + 2, timestamp=1.12)]
    events4 = detector.update(obs4, timestamp=1.12)
    assert len(events4) == 0
    assert "C4" in detector.active_notes

    # 5. Finger lifts upward -> note_off
    obs5 = [FingerObservation("Right:8", "Right", 8, c4_x, c4_y - 25, timestamp=1.18)]
    events5 = detector.update(obs5, timestamp=1.18)
    assert len(events5) == 1
    assert events5[0].event_type == "note_off"
    assert events5[0].note_name == "C4"
    assert "C4" not in detector.active_notes


def test_polyphonic_multitouch_and_chords():
    kb = PianoKeyboard(start_octave=4, num_octaves=1)
    corners = [(0.0, 0.0), (1000.0, 0.0), (1000.0, 500.0), (0.0, 500.0)]
    surface = SurfacePlane(corners)
    detector = TapDetector(keyboard=kb, surface=surface, sensitivity=0.8, cooldown_s=0.02)

    c4_x, c4_y = surface.uv_to_pixel((kb.keys_by_name["C4"].u0 + kb.keys_by_name["C4"].u1) * 0.5, 0.8)
    e4_x, e4_y = surface.uv_to_pixel((kb.keys_by_name["E4"].u0 + kb.keys_by_name["E4"].u1) * 0.5, 0.8)
    g4_x, g4_y = surface.uv_to_pixel((kb.keys_by_name["G4"].u0 + kb.keys_by_name["G4"].u1) * 0.5, 0.8)

    # Simultaneous strike with 3 fingers (C Major chord)
    # Frame 1: initial pos
    t0 = 2.0
    f1 = FingerObservation("Left:4", "Left", 4, c4_x, c4_y - 50, t0)
    f2 = FingerObservation("Right:8", "Right", 8, e4_x, e4_y - 50, t0)
    f3 = FingerObservation("Right:12", "Right", 12, g4_x, g4_y - 50, t0)
    detector.update([f1, f2, f3], t0)

    # Frame 2: fast strike down
    t1 = 2.03
    f1 = FingerObservation("Left:4", "Left", 4, c4_x, c4_y, t1)
    f2 = FingerObservation("Right:8", "Right", 8, e4_x, e4_y, t1)
    f3 = FingerObservation("Right:12", "Right", 12, g4_x, g4_y, t1)
    detector.update([f1, f2, f3], t1)

    # Frame 3: impact deceleration
    t2 = 2.06
    f1 = FingerObservation("Left:4", "Left", 4, c4_x, c4_y + 1, t2)
    f2 = FingerObservation("Right:8", "Right", 8, e4_x, e4_y + 1, t2)
    f3 = FingerObservation("Right:12", "Right", 12, g4_x, g4_y + 1, t2)
    events = detector.update([f1, f2, f3], t2)

    notes_on = {ev.note_name for ev in events if ev.event_type == "note_on"}
    assert notes_on == {"C4", "E4", "G4"}
    assert detector.active_notes == {"C4", "E4", "G4"}


def test_melody_trainer():
    trainer = MelodyTrainer()
    assert trainer.target_note is None

    trainer.toggle()
    assert trainer.enabled is True
    first_note = trainer.target_note
    assert first_note == "C4"

    # Wrong note -> no advance
    assert trainer.on_note_played("G4") is False
    assert trainer.target_note == "C4"

    # Correct note -> advance
    assert trainer.on_note_played("C4") is True
    assert trainer.target_note == "D4"
