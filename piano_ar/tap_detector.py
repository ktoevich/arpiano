"""Hit & Tap Detector: kinematic downward-strike + deceleration tap detection."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Dict, List, Optional, Sequence, Set

import numpy as np

from .keyboard import PianoKey, PianoKeyboard
from .surface import SurfacePlane


@dataclass(frozen=True)
class FingerObservation:
    """Single tracked fingertip measurement in smoothed pixel coordinates."""

    finger_id: str
    hand_label: str
    landmark_idx: int
    x_px: float
    y_px: float
    timestamp: float
    z_rel: float = 0.0


@dataclass(frozen=True)
class TapEvent:
    """Discrete note event emitted when a finger strikes or releases a key."""

    event_type: str  # "note_on" | "note_off"
    note_name: str
    finger_id: str
    velocity: float = 0.0


@dataclass
class FingerDebugInfo:
    """Per-finger diagnostic state for HUD/overlay rendering."""

    finger_id: str
    x_px: float
    y_px: float
    u: float
    v: float
    hovered_note: Optional[str]
    pressed_note: Optional[str]
    down_speed_norm: float
    is_pressed: bool


@dataclass
class _FingerState:
    state: str = "IDLE"  # "IDLE" | "PRESSED"
    active_note: Optional[str] = None
    prev_y_px: Optional[float] = None
    prev_time: Optional[float] = None
    last_seen: float = 0.0
    last_tap_time: float = -10.0
    pressed_time: float = 0.0
    pressed_y_px: float = 0.0
    peak_down_vy: float = 0.0
    peak_time: float = 0.0
    current_vy_norm: float = 0.0
    off_key_frames: int = 0
    last_u: float = -1.0
    last_v: float = -1.0
    last_x_px: float = 0.0
    last_y_px: float = 0.0


class TapDetector:
    """Detects surface taps using downward strike velocity + sharp deceleration.

    Maintains independent state per finger so both hands can play chords
    simultaneously without note sticking or rapid double-triggers.
    """

    def __init__(
        self,
        keyboard: PianoKeyboard,
        surface: SurfacePlane,
        sensitivity: float = 0.60,
        cooldown_s: float = 0.095,
        lost_timeout_s: float = 0.14,
        peak_window_s: float = 0.16,
    ) -> None:
        self.keyboard = keyboard
        self.surface = surface
        self.sensitivity = float(np.clip(sensitivity, 0.1, 1.0))
        self.cooldown_s = cooldown_s
        self.lost_timeout_s = lost_timeout_s
        self.peak_window_s = peak_window_s

        self._fingers: Dict[str, _FingerState] = {}
        self._active_note_holders: Dict[str, Set[str]] = {}
        self.last_debug_info: Dict[str, FingerDebugInfo] = {}

    def set_sensitivity(self, sensitivity: float) -> float:
        """Adjust tap sensitivity in [0.1, 1.0] (higher = lighter tap triggers)."""
        self.sensitivity = float(np.clip(sensitivity, 0.1, 1.0))
        return self.sensitivity

    def set_keyboard(self, keyboard: PianoKeyboard) -> List[TapEvent]:
        """Swap keyboard layout cleanly, releasing any currently held notes."""
        events = self.release_all()
        self.keyboard = keyboard
        return events

    def _strike_threshold(self) -> float:
        """Minimum downward speed (keyboard heights/sec) required to arm a tap."""
        # sensitivity=1.0 -> 0.55 heights/s (very light tap)
        # sensitivity=0.6 -> 1.05 heights/s (natural tap)
        # sensitivity=0.1 -> 1.68 heights/s (firm tap only)
        return 1.80 - 1.25 * self.sensitivity

    @property
    def active_notes(self) -> Set[str]:
        """Set of note names currently held down by at least one finger."""
        return {note for note, holders in self._active_note_holders.items() if holders}

    def release_all(self) -> List[TapEvent]:
        """Force-release every pressed finger and emit note_off events."""
        events: List[TapEvent] = []
        for fid, fstate in self._fingers.items():
            if fstate.state == "PRESSED" and fstate.active_note is not None:
                note = fstate.active_note
                fstate.state = "IDLE"
                fstate.active_note = None
                fstate.off_key_frames = 0
                if self._remove_holder(note, fid):
                    events.append(TapEvent("note_off", note, fid, 0.0))
        return events

    def _add_holder(self, note: str, finger_id: str) -> bool:
        """Register finger holding note; return True if note transitioned off->on."""
        holders = self._active_note_holders.setdefault(note, set())
        was_empty = len(holders) == 0
        holders.add(finger_id)
        return was_empty

    def _remove_holder(self, note: str, finger_id: str) -> bool:
        """Unregister finger holding note; return True if note is now fully released."""
        holders = self._active_note_holders.get(note)
        if not holders:
            return False
        holders.discard(finger_id)
        if not holders:
            del self._active_note_holders[note]
            return True
        return False

    def update(
        self,
        observations: Sequence[FingerObservation],
        timestamp: Optional[float] = None,
    ) -> List[TapEvent]:
        """Process tracked fingertips for a frame and return note_on/note_off events."""
        now = (
            timestamp
            if timestamp is not None
            else (observations[0].timestamp if observations else 0.0)
        )
        events: List[TapEvent] = []
        seen_ids: Set[str] = set()
        new_debug: Dict[str, FingerDebugInfo] = {}

        strike_thresh = self._strike_threshold()

        for obs in observations:
            seen_ids.add(obs.finger_id)
            fstate = self._fingers.setdefault(obs.finger_id, _FingerState())

            u, v = self.surface.pixel_to_uv(obs.x_px, obs.y_px)
            key: Optional[PianoKey] = self.keyboard.key_at(u, v)
            local_h = self.surface.local_vertical_scale(u)

            vy_norm = 0.0
            if fstate.prev_y_px is not None and fstate.prev_time is not None:
                dt = obs.timestamp - fstate.prev_time
                if 1e-4 <= dt <= 0.25:
                    dy_px = obs.y_px - fstate.prev_y_px
                    vy_norm = dy_px / (dt * local_h)

            # Update peak downward strike speed within short time window
            if obs.timestamp - fstate.peak_time > self.peak_window_s:
                fstate.peak_down_vy *= 0.4
            if vy_norm >= fstate.peak_down_vy:
                fstate.peak_down_vy = vy_norm
                fstate.peak_time = obs.timestamp
            elif vy_norm < 0.0:
                # Moving upward cancels lingering downward strike momentum
                fstate.peak_down_vy = max(0.0, fstate.peak_down_vy * 0.5)

            fstate.current_vy_norm = vy_norm
            fstate.prev_y_px = obs.y_px
            fstate.prev_time = obs.timestamp
            fstate.last_seen = obs.timestamp
            fstate.last_u = u
            fstate.last_v = v
            fstate.last_x_px = obs.x_px
            fstate.last_y_px = obs.y_px

            if fstate.state == "IDLE":
                # Strike armed if finger moved down fast recently and now decelerated on surface
                armed = fstate.peak_down_vy >= strike_thresh
                decelerated = (
                    vy_norm <= fstate.peak_down_vy * 0.40
                    or vy_norm <= 0.35
                )
                cooldown_ok = (obs.timestamp - fstate.last_tap_time) >= self.cooldown_s

                if key is not None and armed and decelerated and cooldown_ok:
                    velocity = self._compute_velocity(fstate.peak_down_vy, strike_thresh)
                    fstate.state = "PRESSED"
                    fstate.active_note = key.name
                    fstate.pressed_time = obs.timestamp
                    fstate.last_tap_time = obs.timestamp
                    fstate.pressed_y_px = obs.y_px
                    fstate.peak_down_vy = 0.0
                    fstate.off_key_frames = 0

                    if self._add_holder(key.name, obs.finger_id):
                        events.append(TapEvent("note_on", key.name, obs.finger_id, velocity))
            else:
                # PRESSED state: check release conditions to prevent stuck notes
                held_time = obs.timestamp - fstate.pressed_time
                lift_thresh_px = max(8.0, local_h * 0.032)
                lifted_above_surface = obs.y_px < (fstate.pressed_y_px - lift_thresh_px)
                moving_up_fast = vy_norm < -0.55 and held_time >= 0.035

                if key is None or key.name != fstate.active_note:
                    fstate.off_key_frames += 1
                else:
                    fstate.off_key_frames = 0

                if lifted_above_surface or moving_up_fast or fstate.off_key_frames >= 2:
                    released_note = fstate.active_note
                    fstate.state = "IDLE"
                    fstate.active_note = None
                    fstate.off_key_frames = 0
                    if released_note is not None and self._remove_holder(
                        released_note, obs.finger_id
                    ):
                        events.append(TapEvent("note_off", released_note, obs.finger_id, 0.0))

            new_debug[obs.finger_id] = FingerDebugInfo(
                finger_id=obs.finger_id,
                x_px=obs.x_px,
                y_px=obs.y_px,
                u=u,
                v=v,
                hovered_note=key.name if key else None,
                pressed_note=fstate.active_note,
                down_speed_norm=max(0.0, vy_norm),
                is_pressed=(fstate.state == "PRESSED"),
            )

        # Release fingers that disappeared from camera view past timeout
        if now > 0.0:
            stale_ids: List[str] = []
            for fid, fstate in self._fingers.items():
                if fid in seen_ids:
                    continue
                if (now - fstate.last_seen) >= self.lost_timeout_s:
                    if fstate.state == "PRESSED" and fstate.active_note is not None:
                        note = fstate.active_note
                        if self._remove_holder(note, fid):
                            events.append(TapEvent("note_off", note, fid, 0.0))
                    stale_ids.append(fid)
            for fid in stale_ids:
                del self._fingers[fid]

        self.last_debug_info = new_debug
        return events

    @staticmethod
    def _compute_velocity(peak_down_vy: float, strike_thresh: float) -> float:
        """Map peak downward strike speed to musical velocity in [0.30, 1.0]."""
        high = max(strike_thresh + 0.5, strike_thresh * 3.0)
        ratio = (peak_down_vy - strike_thresh) / (high - strike_thresh)
        return float(np.clip(0.30 + 0.70 * ratio, 0.30, 1.0))
