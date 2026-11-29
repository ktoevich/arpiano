"""Optional melody guide / training helper for highlighting next notes."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Dict, List, Optional, Sequence, Tuple


MELODIES: Dict[str, Tuple[str, ...]] = {
    "C Major Scale": ("C4", "D4", "E4", "F4", "G4", "A4", "B4", "C5"),
    "Ode to Joy": (
        "E4", "E4", "F4", "G4", "G4", "F4", "E4", "D4",
        "C4", "C4", "D4", "E4", "E4", "D4", "D4",
    ),
    "Twinkle Star": (
        "C4", "C4", "G4", "G4", "A4", "A4", "G4",
        "F4", "F4", "E4", "E4", "D4", "D4", "C4",
    ),
}


@dataclass
class MelodyTrainer:
    """Tracks progress through a simple practice melody."""

    enabled: bool = False
    melody_names: Tuple[str, ...] = tuple(MELODIES.keys())
    melody_index: int = 0
    step_index: int = 0

    @property
    def current_name(self) -> str:
        return self.melody_names[self.melody_index]

    @property
    def current_notes(self) -> Tuple[str, ...]:
        return MELODIES[self.current_name]

    @property
    def target_note(self) -> Optional[str]:
        if not self.enabled:
            return None
        notes = self.current_notes
        return notes[self.step_index % len(notes)]

    def toggle(self) -> bool:
        self.enabled = not self.enabled
        if self.enabled:
            self.step_index = 0
        return self.enabled

    def next_melody(self) -> str:
        self.melody_index = (self.melody_index + 1) % len(self.melody_names)
        self.step_index = 0
        return self.current_name

    def on_note_played(self, note_name: str) -> bool:
        """Advance step if the played note matches the target note."""
        if not self.enabled:
            return False
        if note_name == self.target_note:
            self.step_index = (self.step_index + 1) % len(self.current_notes)
            return True
        return False
