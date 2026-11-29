"""Piano keyboard layout, normalized geometry, and hit-testing."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Optional

NOTE_NAMES = ("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")
WHITE_SEMITONES = (0, 2, 4, 5, 7, 9, 11)
# Semitone -> (left_white_offset_in_octave, ergonomic_shift_in_white_widths)
BLACK_KEY_SPEC: dict[int, tuple[int, float]] = {
    1: (0, -0.08),   # C# between C(0) and D(1)
    3: (1, 0.08),    # D# between D(1) and E(2)
    6: (3, -0.10),   # F# between F(3) and G(4)
    8: (4, 0.00),    # G# between G(4) and A(5)
    10: (5, 0.10),   # A# between A(5) and B(6)
}

BLACK_KEY_WIDTH_RATIO = 0.58
BLACK_KEY_HEIGHT_RATIO = 0.62


@dataclass(frozen=True)
class PianoKey:
    """Single piano key in normalized [0, 1] x [0, 1] keyboard coordinates."""

    midi: int
    name: str
    frequency: float
    is_black: bool
    u0: float
    v0: float
    u1: float
    v1: float

    @property
    def center_uv(self) -> tuple[float, float]:
        return ((self.u0 + self.u1) * 0.5, (self.v0 + self.v1) * 0.5)

    def contains(self, u: float, v: float) -> bool:
        return self.u0 <= u <= self.u1 and self.v0 <= v <= self.v1


def midi_to_note_name(midi: int) -> str:
    """Convert MIDI note number (e.g. 60) to scientific pitch name ('C4')."""
    octave = (midi // 12) - 1
    return f"{NOTE_NAMES[midi % 12]}{octave}"


def midi_to_frequency(midi: int) -> float:
    """Convert MIDI note number to equal-temperament frequency in Hz (A4=440)."""
    return 440.0 * (2.0 ** ((midi - 69) / 12.0))


class PianoKeyboard:
    """Generates piano keys for N octaves and resolves (u, v) hits."""

    def __init__(self, start_octave: int = 4, num_octaves: int = 2) -> None:
        if not 1 <= num_octaves <= 4:
            raise ValueError("num_octaves must be between 1 and 4")
        if not 1 <= start_octave <= 6:
            raise ValueError("start_octave must be between 1 and 6")

        self.start_octave = start_octave
        self.num_octaves = num_octaves
        self.white_keys: list[PianoKey] = []
        self.black_keys: list[PianoKey] = []
        self.keys_by_name: dict[str, PianoKey] = {}
        self._build_keys()

    def _build_keys(self) -> None:
        total_whites = 7 * self.num_octaves
        white_w = 1.0 / total_whites
        black_w = white_w * BLACK_KEY_WIDTH_RATIO

        white_index = 0
        for octave_offset in range(self.num_octaves):
            octave = self.start_octave + octave_offset
            base_midi = (octave + 1) * 12

            for semitone in range(12):
                midi = base_midi + semitone
                name = midi_to_note_name(midi)
                freq = midi_to_frequency(midi)

                if semitone in BLACK_KEY_SPEC:
                    local_white, shift = BLACK_KEY_SPEC[semitone]
                    boundary_u = (octave_offset * 7 + local_white + 1) * white_w
                    center_u = boundary_u + shift * white_w
                    key = PianoKey(
                        midi=midi,
                        name=name,
                        frequency=freq,
                        is_black=True,
                        u0=center_u - black_w * 0.5,
                        v0=0.0,
                        u1=center_u + black_w * 0.5,
                        v1=BLACK_KEY_HEIGHT_RATIO,
                    )
                    self.black_keys.append(key)
                else:
                    u0 = white_index * white_w
                    u1 = (white_index + 1) * white_w
                    key = PianoKey(
                        midi=midi,
                        name=name,
                        frequency=freq,
                        is_black=False,
                        u0=u0,
                        v0=0.0,
                        u1=u1,
                        v1=1.0,
                    )
                    self.white_keys.append(key)
                    white_index += 1

                self.keys_by_name[name] = key

    @property
    def all_keys(self) -> list[PianoKey]:
        """All keys in draw order (white keys first, black keys on top)."""
        return self.white_keys + self.black_keys

    def key_at(self, u: float, v: float) -> Optional[PianoKey]:
        """Return the topmost key at normalized keyboard coordinates (u, v).

        Returns None when (u, v) falls outside the keyboard rectangle [0, 1]^2.
        """
        if not (0.0 <= u <= 1.0 and 0.0 <= v <= 1.0):
            return None

        # Black keys sit visually and physically on top of white keys.
        for key in self.black_keys:
            if key.contains(u, v):
                return key
        for key in self.white_keys:
            if key.contains(u, v):
                return key
        return None
