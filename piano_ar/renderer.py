"""AR Overlay Renderer: perspective keyboard, fingertips, calibration, and HUD."""

from __future__ import annotations

from typing import Dict, Iterable, Optional, Sequence, Set, Tuple

import cv2
import numpy as np

from .audio_engine import TIMBRE_LABELS
from .hand_pose import HAND_CONNECTIONS, TrackedHand
from .keyboard import PianoKey, PianoKeyboard
from .surface import SurfacePlane
from .tap_detector import FingerDebugInfo


def _draw_key_polygon(
    overlay: np.ndarray,
    quad: np.ndarray,
    fill_bgr: Tuple[int, int, int],
    border_bgr: Tuple[int, int, int],
    border_thickness: int = 2,
) -> None:
    cv2.fillConvexPoly(overlay, quad, fill_bgr, lineType=cv2.LINE_AA)
    cv2.polylines(overlay, [quad], isClosed=True, color=border_bgr, thickness=border_thickness, lineType=cv2.LINE_AA)


def render_ar_scene(
    frame_bgr: np.ndarray,
    keyboard: PianoKeyboard,
    surface: SurfacePlane,
    tracked_hands: Sequence[TrackedHand],
    finger_debug: Dict[str, FingerDebugInfo],
    active_notes: Set[str],
    target_note: Optional[str] = None,
    show_labels: bool = True,
    cursor_xy: Optional[Tuple[int, int]] = None,
    fps: float = 0.0,
    timbre: str = "piano",
    sensitivity: float = 0.6,
    volume: float = 0.85,
    melody_name: Optional[str] = None,
) -> np.ndarray:
    """Compose the AR piano keyboard, hand skeleton, calibration, and HUD."""
    canvas = frame_bgr.copy()
    overlay = frame_bgr.copy()

    hovered_notes = {
        info.hovered_note
        for info in finger_debug.values()
        if info.hovered_note is not None and not info.is_pressed
    }

    # 1. Draw white keys first, then black keys on top
    for key in keyboard.white_keys:
        quad = surface.key_quad_pixels(key.u0, key.v0, key.u1, key.v1)
        if key.name in active_notes:
            fill = (95, 225, 130)
            border = (40, 175, 70)
        elif target_note == key.name:
            fill = (120, 220, 255)
            border = (30, 180, 255)
        elif key.name in hovered_notes:
            fill = (255, 240, 200)
            border = (200, 170, 90)
        else:
            fill = (242, 244, 248)
            border = (110, 115, 125)
        _draw_key_polygon(overlay, quad, fill, border, border_thickness=2)

    for key in keyboard.black_keys:
        quad = surface.key_quad_pixels(key.u0, key.v0, key.u1, key.v1)
        if key.name in active_notes:
            fill = (70, 205, 255)
            border = (20, 150, 220)
        elif target_note == key.name:
            fill = (40, 175, 240)
            border = (80, 230, 255)
        elif key.name in hovered_notes:
            fill = (75, 82, 95)
            border = (180, 190, 210)
        else:
            fill = (28, 30, 36)
            border = (70, 74, 84)
        _draw_key_polygon(overlay, quad, fill, border, border_thickness=2)

    # Blend AR keys softly over the real table/fingers
    cv2.addWeighted(overlay, 0.52, canvas, 0.48, 0.0, dst=canvas)

    # Re-draw crisp outer border and note labels on top of blended layer
    outer_quad = surface.key_quad_pixels(0.0, 0.0, 1.0, 1.0)
    cv2.polylines(canvas, [outer_quad], True, (220, 230, 245), 2, cv2.LINE_AA)

    if show_labels:
        _draw_key_labels(canvas, keyboard, surface, active_notes, target_note)

    # 2. Draw hand landmarks and fingertip tap indicators
    _draw_hands(canvas, tracked_hands, finger_debug)

    # 3. Draw calibration overlay if calibrating
    if surface.calibrating:
        _draw_calibration_overlay(canvas, surface, cursor_xy)

    # 4. Draw top & bottom HUD bars
    _draw_hud(
        canvas=canvas,
        keyboard=keyboard,
        active_notes=active_notes,
        target_note=target_note,
        melody_name=melody_name,
        fps=fps,
        timbre=timbre,
        sensitivity=sensitivity,
        volume=volume,
        calibrating=surface.calibrating,
    )
    return canvas


def _draw_key_labels(
    canvas: np.ndarray,
    keyboard: PianoKeyboard,
    surface: SurfacePlane,
    active_notes: Set[str],
    target_note: Optional[str],
) -> None:
    font = cv2.FONT_HERSHEY_SIMPLEX
    scale = 0.44 if keyboard.num_octaves <= 2 else 0.34
    for key in keyboard.white_keys:
        cx, cy = surface.uv_to_pixel((key.u0 + key.u1) * 0.5, 0.87)
        color = (15, 70, 25) if key.name in active_notes else (35, 40, 48)
        if target_note == key.name:
            color = (0, 95, 190)
        (tw, th), _ = cv2.getTextSize(key.name, font, scale, 1)
        cv2.putText(
            canvas,
            key.name,
            (int(cx - tw * 0.5), int(cy + th * 0.5)),
            font,
            scale,
            color,
            1,
            cv2.LINE_AA,
        )

    if keyboard.num_octaves <= 2:
        for key in keyboard.black_keys:
            cx, cy = surface.uv_to_pixel((key.u0 + key.u1) * 0.5, 0.46)
            color = (20, 20, 25) if key.name in active_notes else (235, 238, 245)
            (tw, th), _ = cv2.getTextSize(key.name, font, 0.33, 1)
            cv2.putText(
                canvas,
                key.name,
                (int(cx - tw * 0.5), int(cy + th * 0.5)),
                font,
                0.33,
                color,
                1,
                cv2.LINE_AA,
            )


def _draw_hands(
    canvas: np.ndarray,
    tracked_hands: Sequence[TrackedHand],
    finger_debug: Dict[str, FingerDebugInfo],
) -> None:
    for hand in tracked_hands:
        pts = hand.landmarks_px
        for a, b in HAND_CONNECTIONS:
            if a < len(pts) and b < len(pts):
                cv2.line(canvas, pts[a], pts[b], (185, 200, 220), 1, cv2.LINE_AA)
        for idx, (x, y) in enumerate(pts):
            if idx not in (4, 8, 12, 16, 20):
                cv2.circle(canvas, (x, y), 2, (160, 175, 195), -1, cv2.LINE_AA)

        for tip in hand.fingertips:
            info = finger_debug.get(tip.finger_id)
            cx, cy = int(round(tip.x_px)), int(round(tip.y_px))
            if info is not None and info.is_pressed:
                cv2.circle(canvas, (cx, cy), 12, (70, 245, 120), 2, cv2.LINE_AA)
                cv2.circle(canvas, (cx, cy), 6, (70, 245, 120), -1, cv2.LINE_AA)
            elif info is not None and info.hovered_note is not None:
                cv2.circle(canvas, (cx, cy), 9, (255, 215, 90), 2, cv2.LINE_AA)
                cv2.circle(canvas, (cx, cy), 4, (255, 245, 200), -1, cv2.LINE_AA)
            else:
                cv2.circle(canvas, (cx, cy), 6, (180, 195, 215), 1, cv2.LINE_AA)


def _draw_calibration_overlay(
    canvas: np.ndarray,
    surface: SurfacePlane,
    cursor_xy: Optional[Tuple[int, int]],
) -> None:
    pts = [(int(round(x)), int(round(y))) for x, y in surface.pending_points]
    for i, pt in enumerate(pts):
        cv2.circle(canvas, pt, 8, (0, 210, 255), -1, cv2.LINE_AA)
        cv2.putText(
            canvas,
            str(i + 1),
            (pt[0] + 10, pt[1] - 8),
            cv2.FONT_HERSHEY_SIMPLEX,
            0.65,
            (0, 225, 255),
            2,
            cv2.LINE_AA,
        )
        if i > 0:
            cv2.line(canvas, pts[i - 1], pt, (0, 210, 255), 2, cv2.LINE_AA)

    if pts and cursor_xy is not None:
        cv2.line(canvas, pts[-1], cursor_xy, (0, 175, 220), 1, cv2.LINE_AA)


def _draw_hud(
    canvas: np.ndarray,
    keyboard: PianoKeyboard,
    active_notes: Set[str],
    target_note: Optional[str],
    melody_name: Optional[str],
    fps: float,
    timbre: str,
    sensitivity: float,
    volume: float,
    calibrating: bool,
) -> None:
    h, w = canvas.shape[:2]
    hud_overlay = canvas.copy()
    cv2.rectangle(hud_overlay, (0, 0), (w, 46), (18, 22, 28), -1)
    cv2.rectangle(hud_overlay, (0, h - 30), (w, h), (18, 22, 28), -1)
    cv2.addWeighted(hud_overlay, 0.72, canvas, 0.28, 0.0, dst=canvas)

    font = cv2.FONT_HERSHEY_SIMPLEX
    timbre_label = TIMBRE_LABELS.get(timbre, timbre)
    notes_str = " ".join(sorted(active_notes)) if active_notes else "-"
    top_text = (
        f"AR Piano | FPS: {fps:4.1f} | {timbre_label} | "
        f"Oct: {keyboard.num_octaves} (C{keyboard.start_octave}) | "
        f"Sens: {int(round(sensitivity * 100))}% | Vol: {int(round(volume * 100))}% | "
        f"Active: {notes_str}"
    )
    cv2.putText(canvas, top_text, (14, 29), font, 0.54, (238, 242, 248), 1, cv2.LINE_AA)

    if calibrating:
        banner = "CALIBRATION: Click 4 desk corners around piano | Z: Undo | Esc: Cancel"
        cv2.putText(canvas, banner, (14, h - 9), font, 0.52, (90, 230, 255), 1, cv2.LINE_AA)
    else:
        if target_note is not None and melody_name is not None:
            guide_text = f"Guide [{melody_name}] -> Next: {target_note}"
            cv2.putText(canvas, guide_text, (14, 72), font, 0.62, (95, 225, 255), 2, cv2.LINE_AA)
        controls = (
            "C: Calibrate | R: Reset | +/-: Size | W/S: Height | 1-3: Octaves | "
            "Tab: Timbre | [/]: Sens | ,/.: Vol | T: Guide | L: Labels | Q: Quit"
        )
        cv2.putText(canvas, controls, (14, h - 9), font, 0.44, (205, 212, 224), 1, cv2.LINE_AA)
