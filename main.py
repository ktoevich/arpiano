"""Virtual AR Piano entry point — connects all 4 modules in real time."""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path
from typing import Optional, Tuple

import cv2

from piano_ar.audio_engine import TIMBRES, AudioEngine
from piano_ar.hand_pose import HandPoseTracker
from piano_ar.keyboard import PianoKeyboard
from piano_ar.renderer import render_ar_scene
from piano_ar.surface import CameraStream, SurfacePlane
from piano_ar.tap_detector import TapDetector
from piano_ar.trainer import MelodyTrainer

WINDOW_NAME = "Virtual AR Piano"


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Virtual AR Desk Piano")
    parser.add_argument("--camera", type=int, default=0, help="Camera index (default: 0)")
    parser.add_argument("--width", type=int, default=1280, help="Capture width")
    parser.add_argument("--height", type=int, default=720, help="Capture height")
    parser.add_argument("--octaves", type=int, default=2, choices=[1, 2, 3], help="Number of octaves")
    parser.add_argument("--start-octave", type=int, default=4, choices=[2, 3, 4, 5], help="Starting octave")
    parser.add_argument("--timbre", type=str, default="piano", choices=TIMBRES, help="Initial instrument timbre")
    parser.add_argument("--sensitivity", type=float, default=0.60, help="Tap sensitivity [0.1..1.0]")
    parser.add_argument("--volume", type=float, default=0.85, help="Master volume [0.0..1.0]")
    parser.add_argument("--no-mirror", action="store_true", help="Disable horizontal selfie mirror flip")
    parser.add_argument(
        "--calibration",
        type=Path,
        default=Path("calibration.json"),
        help="Path to surface calibration JSON",
    )
    parser.add_argument(
        "--model",
        type=Path,
        default=Path("models/hand_landmarker.task"),
        help="Path to MediaPipe hand_landmarker.task model",
    )
    return parser.parse_args(argv)


class PianoApp:
    """Coordinates Video/Surface, HandPose, TapDetector, and AudioEngine."""

    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.calibration_path: Path = args.calibration

        self.camera = CameraStream(
            device_index=args.camera,
            width=args.width,
            height=args.height,
            mirror=not args.no_mirror,
        )
        if not self.camera.is_opened:
            raise RuntimeError(
                f"Could not open camera index {args.camera}. "
                "Try --camera 1 or check /dev/video* permissions."
            )

        self.camera.start()
        cam_w, cam_h = self.camera.actual_size()

        self.surface = SurfacePlane(SurfacePlane.default_corners(cam_w, cam_h))
        self.surface.load(self.calibration_path)

        self.keyboard = PianoKeyboard(
            start_octave=args.start_octave,
            num_octaves=args.octaves,
        )
        self.hand_pose = HandPoseTracker(model_path=args.model)
        self.tap_detector = TapDetector(
            keyboard=self.keyboard,
            surface=self.surface,
            sensitivity=args.sensitivity,
        )
        self.audio = AudioEngine(
            timbre=args.timbre,
            master_volume=args.volume,
        )
        self.trainer = MelodyTrainer()

        self.show_labels = True
        self.cursor_xy: Optional[Tuple[int, int]] = None
        self._mouse_note: Optional[str] = None
        self._frame_dims: Tuple[int, int] = (cam_w, cam_h)

    def _on_mouse(self, event: int, x: int, y: int, flags: int, param: object) -> None:
        del flags, param
        self.cursor_xy = (x, y)

        if self.surface.calibrating:
            if event == cv2.EVENT_LBUTTONDOWN:
                self.audio.play_click(0.45)
                completed = self.surface.add_calibration_point(x, y)
                if completed:
                    self.surface.save(self.calibration_path)
            return

        # Convenience mouse-click preview for testing keys without hands
        if event == cv2.EVENT_LBUTTONDOWN:
            u, v = self.surface.pixel_to_uv(x, y)
            key = self.keyboard.key_at(u, v)
            if key is not None:
                self._mouse_note = key.name
                self.audio.note_on(key.name, velocity=0.82)
                self.trainer.on_note_played(key.name)
        elif event == cv2.EVENT_LBUTTONUP:
            if self._mouse_note is not None:
                self.audio.note_off(self._mouse_note)
                self._mouse_note = None

    def _handle_key(self, key_code: int) -> bool:
        """Process keyboard shortcuts; return False to quit."""
        if key_code == -1:
            return True
        ch = key_code & 0xFF

        if ch in (ord("q"), ord("Q")):
            return False
        if ch == 27:  # Esc
            if self.surface.calibrating:
                self.surface.cancel_calibration()
            else:
                return False
        elif ch in (ord("c"), ord("C")):
            for ev in self.tap_detector.release_all():
                self.audio.note_off(ev.note_name)
            self.surface.start_calibration()
        elif ch in (ord("z"), ord("Z")) and self.surface.calibrating:
            self.surface.undo_calibration_point()
        elif ch in (ord("r"), ord("R")):
            w, h = self._frame_dims
            self.surface.cancel_calibration()
            self.surface.set_corners(SurfacePlane.default_corners(w, h), reorder=False)
            self.surface.save(self.calibration_path)
        elif ch in (ord("+"), ord("=")):
            self.surface.adjust_scale(1.06)
            self.surface.save(self.calibration_path)
        elif ch in (ord("-"),):
            self.surface.adjust_scale(0.94)
            self.surface.save(self.calibration_path)
        elif ch in (ord("w"), ord("W")):
            self.surface.adjust_height(-10.0)
            self.surface.save(self.calibration_path)
        elif ch in (ord("s"), ord("S")):
            self.surface.adjust_height(10.0)
            self.surface.save(self.calibration_path)
        elif ch in (ord("1"), ord("2"), ord("3")):
            octaves = int(chr(ch))
            self._set_keyboard(self.keyboard.start_octave, octaves)
        elif ch == 9:  # Tab
            self.audio.cycle_timbre()
        elif ch == ord("["):
            self.tap_detector.set_sensitivity(self.tap_detector.sensitivity - 0.05)
        elif ch == ord("]"):
            self.tap_detector.set_sensitivity(self.tap_detector.sensitivity + 0.05)
        elif ch == ord(","):
            self.audio.set_volume(self.audio.master_volume - 0.08)
        elif ch == ord("."):
            self.audio.set_volume(self.audio.master_volume + 0.08)
        elif ch in (ord("l"), ord("L")):
            self.show_labels = not self.show_labels
        elif ch in (ord("t"), ord("T")):
            self.trainer.toggle()
        elif ch in (ord("n"), ord("N")) and self.trainer.enabled:
            self.trainer.next_melody()

        return True

    def _set_keyboard(self, start_octave: int, num_octaves: int) -> None:
        self.keyboard = PianoKeyboard(start_octave=start_octave, num_octaves=num_octaves)
        for ev in self.tap_detector.set_keyboard(self.keyboard):
            self.audio.note_off(ev.note_name)

    def run(self) -> None:
        cv2.namedWindow(WINDOW_NAME, cv2.WINDOW_NORMAL)
        cv2.setMouseCallback(WINDOW_NAME, self._on_mouse)

        last_frame_id = -1
        fps_ema = 0.0
        prev_loop_t = time.perf_counter()

        try:
            while True:
                ok, frame, frame_id = self.camera.read()
                if not ok or frame is None or frame_id == last_frame_id:
                    if not self._handle_key(cv2.waitKey(1)):
                        break
                    time.sleep(0.002)
                    continue

                last_frame_id = frame_id
                now = time.perf_counter()
                dt = max(1e-4, now - prev_loop_t)
                prev_loop_t = now
                inst_fps = 1.0 / dt
                fps_ema = inst_fps if fps_ema == 0.0 else (0.9 * fps_ema + 0.1 * inst_fps)

                h, w = frame.shape[:2]
                self._frame_dims = (w, h)

                if self.surface.calibrating:
                    observations, tracked_hands = [], []
                else:
                    observations, tracked_hands = self.hand_pose.process(frame, now)
                    events = self.tap_detector.update(observations, timestamp=now)
                    for ev in events:
                        if ev.event_type == "note_on":
                            self.audio.note_on(ev.note_name, velocity=ev.velocity)
                            self.trainer.on_note_played(ev.note_name)
                        elif ev.event_type == "note_off":
                            self.audio.note_off(ev.note_name)

                active = set(self.tap_detector.active_notes)
                if self._mouse_note is not None:
                    active.add(self._mouse_note)

                rendered = render_ar_scene(
                    frame_bgr=frame,
                    keyboard=self.keyboard,
                    surface=self.surface,
                    tracked_hands=tracked_hands,
                    finger_debug=self.tap_detector.last_debug_info,
                    active_notes=active,
                    target_note=self.trainer.target_note,
                    show_labels=self.show_labels,
                    cursor_xy=self.cursor_xy,
                    fps=fps_ema,
                    timbre=self.audio.timbre,
                    sensitivity=self.tap_detector.sensitivity,
                    volume=self.audio.master_volume,
                    melody_name=self.trainer.current_name if self.trainer.enabled else None,
                )

                cv2.imshow(WINDOW_NAME, rendered)
                if not self._handle_key(cv2.waitKey(1)):
                    break
        finally:
            self.close()

    def close(self) -> None:
        self.camera.stop()
        self.hand_pose.close()
        self.audio.close()
        cv2.destroyAllWindows()


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    try:
        app = PianoApp(args)
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    app.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
