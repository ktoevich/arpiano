"""Video & Surface Module: threaded camera capture and 4-corner desk homography."""

from __future__ import annotations

import json
import threading
import time
from pathlib import Path
from typing import Iterable, Optional, Sequence

import cv2
import numpy as np

CornerPoints = list[tuple[float, float]]


def _order_quad_corners(points: Sequence[tuple[float, float]]) -> CornerPoints:
    """Order 4 points consistently as [top-left, top-right, bottom-right, bottom-left]."""
    pts = np.asarray(points, dtype=np.float32)
    if pts.shape != (4, 2):
        raise ValueError("Expected exactly 4 (x, y) corner points")

    s = pts.sum(axis=1)
    diff = np.diff(pts, axis=1).ravel()
    tl = pts[int(np.argmin(s))]
    br = pts[int(np.argmax(s))]
    tr = pts[int(np.argmin(diff))]
    bl = pts[int(np.argmax(diff))]
    return [
        (float(tl[0]), float(tl[1])),
        (float(tr[0]), float(tr[1])),
        (float(br[0]), float(br[1])),
        (float(bl[0]), float(bl[1])),
    ]


class SurfacePlane:
    """Maps between normalized keyboard space (u, v) in [0,1]^2 and image pixels."""

    def __init__(self, corners: Optional[Sequence[tuple[float, float]]] = None) -> None:
        self.corners: CornerPoints = (
            _order_quad_corners(corners)
            if corners is not None
            else self.default_corners(1280, 720)
        )
        self._H: np.ndarray = np.eye(3, dtype=np.float64)
        self._H_inv: np.ndarray = np.eye(3, dtype=np.float64)
        self._recompute_homography()

        # Interactive 4-point calibration state
        self.calibrating: bool = False
        self.pending_points: CornerPoints = []

    @staticmethod
    def default_corners(frame_width: int, frame_height: int) -> CornerPoints:
        """Create a default perspective trapezoid in the lower-middle desk area."""
        w, h = float(frame_width), float(frame_height)
        return [
            (0.16 * w, 0.50 * h),  # top-left (further away on table)
            (0.84 * w, 0.50 * h),  # top-right
            (0.92 * w, 0.86 * h),  # bottom-right (closer to camera)
            (0.08 * w, 0.86 * h),  # bottom-left
        ]

    def _recompute_homography(self) -> None:
        src_uv = np.array(
            [[0.0, 0.0], [1.0, 0.0], [1.0, 1.0], [0.0, 1.0]],
            dtype=np.float32,
        )
        dst_px = np.array(self.corners, dtype=np.float32)
        self._H = cv2.getPerspectiveTransform(src_uv, dst_px)
        self._H_inv = cv2.getPerspectiveTransform(dst_px, src_uv)

    def set_corners(self, corners: Sequence[tuple[float, float]], reorder: bool = True) -> None:
        """Update the 4 desk corners and recompute perspective transforms."""
        if len(corners) != 4:
            raise ValueError("Surface calibration requires exactly 4 corners")
        self.corners = (
            _order_quad_corners(corners)
            if reorder
            else [(float(x), float(y)) for x, y in corners]
        )
        self._recompute_homography()

    def start_calibration(self) -> None:
        """Enter interactive 4-corner calibration mode."""
        self.calibrating = True
        self.pending_points = []

    def cancel_calibration(self) -> None:
        """Exit calibration mode without overwriting the current plane."""
        self.calibrating = False
        self.pending_points = []

    def add_calibration_point(self, x: float, y: float) -> bool:
        """Record a clicked desk corner; returns True when all 4 corners are set."""
        if not self.calibrating:
            return False
        self.pending_points.append((float(x), float(y)))
        if len(self.pending_points) >= 4:
            self.set_corners(self.pending_points[:4], reorder=True)
            self.calibrating = False
            self.pending_points = []
            return True
        return False

    def undo_calibration_point(self) -> None:
        """Remove the last clicked calibration corner."""
        if self.pending_points:
            self.pending_points.pop()

    def adjust_height(self, delta_y_px: float) -> None:
        """Shift the virtual piano surface vertically on screen (table height offset)."""
        shifted = [(x, y + delta_y_px) for x, y in self.corners]
        self.set_corners(shifted, reorder=False)

    def adjust_scale(self, factor: float) -> None:
        """Scale the keyboard quad uniformly around its centroid."""
        pts = np.asarray(self.corners, dtype=np.float64)
        center = pts.mean(axis=0)
        scaled = center + (pts - center) * float(factor)
        self.set_corners([(float(x), float(y)) for x, y in scaled], reorder=False)

    def uv_to_pixel(self, u: float, v: float) -> tuple[float, float]:
        """Project normalized keyboard point (u, v) to image pixel coordinates."""
        pts = np.array([[[float(u), float(v)]]], dtype=np.float32)
        out = cv2.perspectiveTransform(pts, self._H)
        return float(out[0, 0, 0]), float(out[0, 0, 1])

    def pixel_to_uv(self, x: float, y: float) -> tuple[float, float]:
        """Map image pixel coordinates (x, y) to normalized keyboard space (u, v)."""
        pts = np.array([[[float(x), float(y)]]], dtype=np.float32)
        out = cv2.perspectiveTransform(pts, self._H_inv)
        return float(out[0, 0, 0]), float(out[0, 0, 1])

    def key_quad_pixels(self, u0: float, v0: float, u1: float, v1: float) -> np.ndarray:
        """Return a (4, 2) int32 polygon in pixel space for a normalized rectangle."""
        uv_pts = np.array(
            [[[u0, v0], [u1, v0], [u1, v1], [u0, v1]]],
            dtype=np.float32,
        )
        px_pts = cv2.perspectiveTransform(uv_pts, self._H)[0]
        return np.rint(px_pts).astype(np.int32)

    def local_vertical_scale(self, u: float) -> float:
        """Return pixel height of the keyboard column at horizontal coordinate u."""
        u_clamped = float(np.clip(u, 0.0, 1.0))
        top_x, top_y = self.uv_to_pixel(u_clamped, 0.0)
        bot_x, bot_y = self.uv_to_pixel(u_clamped, 1.0)
        return max(30.0, float(np.hypot(bot_x - top_x, bot_y - top_y)))

    def save(self, path: Path | str) -> None:
        """Persist calibrated corners to a JSON file."""
        out_path = Path(path)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        payload = {"corners": [[x, y] for x, y in self.corners]}
        out_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")

    def load(self, path: Path | str) -> bool:
        """Load calibrated corners from JSON if present and valid."""
        in_path = Path(path)
        if not in_path.is_file():
            return False
        try:
            data = json.loads(in_path.read_text(encoding="utf-8"))
            corners = [(float(p[0]), float(p[1])) for p in data["corners"]]
            if len(corners) != 4:
                return False
            self.set_corners(corners, reorder=True)
            return True
        except (OSError, ValueError, KeyError, TypeError):
            return False


class CameraStream:
    """Non-blocking threaded webcam reader keeping only the freshest frame."""

    def __init__(
        self,
        device_index: int = 0,
        width: int = 1280,
        height: int = 720,
        fps: int = 30,
        mirror: bool = True,
    ) -> None:
        self.device_index = device_index
        self.width = width
        self.height = height
        self.fps = fps
        self.mirror = mirror

        self._cap = cv2.VideoCapture(device_index)
        if self._cap.isOpened():
            self._cap.set(cv2.CAP_PROP_FRAME_WIDTH, width)
            self._cap.set(cv2.CAP_PROP_FRAME_HEIGHT, height)
            self._cap.set(cv2.CAP_PROP_FPS, fps)
            self._cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)

        self._lock = threading.Lock()
        self._frame: Optional[np.ndarray] = None
        self._frame_id: int = 0
        self._running: bool = False
        self._thread: Optional[threading.Thread] = None

    @property
    def is_opened(self) -> bool:
        return bool(self._cap is not None and self._cap.isOpened())

    def start(self) -> "CameraStream":
        if not self.is_opened or self._running:
            return self
        self._running = True
        self._thread = threading.Thread(target=self._reader_loop, daemon=True)
        self._thread.start()
        return self

    def _reader_loop(self) -> None:
        while self._running and self._cap.isOpened():
            ok, frame = self._cap.read()
            if not ok or frame is None:
                time.sleep(0.005)
                continue
            if self.mirror:
                frame = cv2.flip(frame, 1)
            with self._lock:
                self._frame = frame
                self._frame_id += 1

    def read(self) -> tuple[bool, Optional[np.ndarray], int]:
        """Return (ok, frame_copy, frame_id) for the latest captured frame."""
        with self._lock:
            if self._frame is None:
                return False, None, self._frame_id
            return True, self._frame.copy(), self._frame_id

    def actual_size(self) -> tuple[int, int]:
        if not self.is_opened:
            return self.width, self.height
        w = int(self._cap.get(cv2.CAP_PROP_FRAME_WIDTH)) or self.width
        h = int(self._cap.get(cv2.CAP_PROP_FRAME_HEIGHT)) or self.height
        return w, h

    def stop(self) -> None:
        self._running = False
        if self._thread is not None:
            self._thread.join(timeout=1.0)
            self._thread = None
        if self._cap is not None:
            self._cap.release()
