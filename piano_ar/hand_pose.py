"""Hand Pose Module: MediaPipe HandLandmarker + One-Euro fingertip smoothing."""

from __future__ import annotations

import math
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple

import cv2
import mediapipe as mp
import numpy as np
from mediapipe.tasks.python import BaseOptions, vision

from .tap_detector import FingerObservation

MODEL_URL = (
    "https://storage.googleapis.com/mediapipe-models/hand_landmarker/"
    "hand_landmarker/float16/1/hand_landmarker.task"
)
FINGERTIP_INDICES = (4, 8, 12, 16, 20)
FINGERTIP_NAMES = {
    4: "thumb",
    8: "index",
    12: "middle",
    16: "ring",
    20: "pinky",
}
HAND_CONNECTIONS: Tuple[Tuple[int, int], ...] = tuple(
    (c.start, c.end) for c in vision.HandLandmarksConnections.HAND_CONNECTIONS
)


def ensure_hand_landmarker_model(model_path: Path | str) -> Path:
    """Ensure the MediaPipe hand_landmarker.task model exists locally."""
    path = Path(model_path)
    if path.is_file() and path.stat().st_size > 1_000_000:
        return path
    path.parent.mkdir(parents=True, exist_ok=True)
    urllib.request.urlretrieve(MODEL_URL, str(path))
    return path


class OneEuroFilter:
    """Adaptive low-pass filter that suppresses jitter at rest without lag on taps."""

    def __init__(
        self,
        min_cutoff: float = 1.6,
        beta: float = 0.04,
        d_cutoff: float = 1.0,
    ) -> None:
        self.min_cutoff = min_cutoff
        self.beta = beta
        self.d_cutoff = d_cutoff
        self._x_prev: Optional[float] = None
        self._dx_prev: float = 0.0
        self._t_prev: Optional[float] = None

    @staticmethod
    def _alpha(cutoff: float, dt: float) -> float:
        tau = 1.0 / (2.0 * math.pi * max(cutoff, 1e-4))
        return 1.0 / (1.0 + tau / max(dt, 1e-4))

    def filter(self, x: float, t: float) -> float:
        if self._t_prev is None or self._x_prev is None:
            self._x_prev = x
            self._dx_prev = 0.0
            self._t_prev = t
            return x

        dt = t - self._t_prev
        if dt <= 1e-5:
            return self._x_prev
        if dt > 0.35:
            # Reset filter after a tracking gap so we snap cleanly to the new position
            self._x_prev = x
            self._dx_prev = 0.0
            self._t_prev = t
            return x

        a_d = self._alpha(self.d_cutoff, dt)
        dx = (x - self._x_prev) / dt
        dx_hat = a_d * dx + (1.0 - a_d) * self._dx_prev

        cutoff = self.min_cutoff + self.beta * abs(dx_hat)
        a = self._alpha(cutoff, dt)
        x_hat = a * x + (1.0 - a) * self._x_prev

        self._x_prev = x_hat
        self._dx_prev = dx_hat
        self._t_prev = t
        return x_hat


@dataclass(frozen=True)
class TrackedHand:
    """All 21 landmarks for one detected hand in pixel coordinates."""

    hand_label: str
    landmarks_px: List[Tuple[int, int]]
    fingertips: List[FingerObservation]


class HandPoseTracker:
    """Tracks up to 2 hands (21 landmarks each) and returns smoothed fingertips."""

    def __init__(
        self,
        model_path: Path | str = Path("models/hand_landmarker.task"),
        max_num_hands: int = 2,
        min_detection_confidence: float = 0.55,
        min_presence_confidence: float = 0.55,
        min_tracking_confidence: float = 0.55,
        smooth_min_cutoff: float = 1.8,
        smooth_beta: float = 0.035,
    ) -> None:
        resolved = ensure_hand_landmarker_model(model_path)
        options = vision.HandLandmarkerOptions(
            base_options=BaseOptions(model_asset_path=str(resolved)),
            running_mode=vision.RunningMode.VIDEO,
            num_hands=max_num_hands,
            min_hand_detection_confidence=min_detection_confidence,
            min_hand_presence_confidence=min_presence_confidence,
            min_tracking_confidence=min_tracking_confidence,
        )
        self._landmarker = vision.HandLandmarker.create_from_options(options)
        self._smooth_min_cutoff = smooth_min_cutoff
        self._smooth_beta = smooth_beta
        self._filters: Dict[str, Tuple[OneEuroFilter, OneEuroFilter, OneEuroFilter]] = {}
        self._last_ts_ms: int = 0

    def _get_filters(
        self, finger_id: str
    ) -> Tuple[OneEuroFilter, OneEuroFilter, OneEuroFilter]:
        pair = self._filters.get(finger_id)
        if pair is None:
            pair = (
                OneEuroFilter(self._smooth_min_cutoff, self._smooth_beta),
                OneEuroFilter(self._smooth_min_cutoff, self._smooth_beta),
                OneEuroFilter(self._smooth_min_cutoff, self._smooth_beta * 0.5),
            )
            self._filters[finger_id] = pair
        return pair

    def process(
        self, frame_bgr: np.ndarray, timestamp: float
    ) -> Tuple[List[FingerObservation], List[TrackedHand]]:
        """Detect hands on a BGR frame and return smoothed fingertip observations."""
        h, w = frame_bgr.shape[:2]
        frame_rgb = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2RGB)
        mp_image = mp.Image(image_format=mp.ImageFormat.SRGB, data=frame_rgb)

        ts_ms = max(self._last_ts_ms + 1, int(timestamp * 1000.0))
        self._last_ts_ms = ts_ms

        result = self._landmarker.detect_for_video(mp_image, ts_ms)

        observations: List[FingerObservation] = []
        tracked_hands: List[TrackedHand] = []
        used_labels: Dict[str, int] = {}

        for hand_idx, landmarks in enumerate(result.hand_landmarks):
            raw_label = "Hand"
            if hand_idx < len(result.handedness) and result.handedness[hand_idx]:
                raw_label = result.handedness[hand_idx][0].category_name or "Hand"

            count = used_labels.get(raw_label, 0) + 1
            used_labels[raw_label] = count
            hand_label = raw_label if count == 1 else f"{raw_label}#{count}"

            lm_px: List[Tuple[int, int]] = [
                (int(round(lm.x * w)), int(round(lm.y * h))) for lm in landmarks
            ]

            hand_tips: List[FingerObservation] = []
            for tip_idx in FINGERTIP_INDICES:
                lm = landmarks[tip_idx]
                finger_id = f"{hand_label}:{tip_idx}"
                fx, fy, fz = self._get_filters(finger_id)
                sx = fx.filter(lm.x * w, timestamp)
                sy = fy.filter(lm.y * h, timestamp)
                sz = fz.filter(lm.z, timestamp)

                obs = FingerObservation(
                    finger_id=finger_id,
                    hand_label=hand_label,
                    landmark_idx=tip_idx,
                    x_px=sx,
                    y_px=sy,
                    timestamp=timestamp,
                    z_rel=sz,
                )
                observations.append(obs)
                hand_tips.append(obs)

            tracked_hands.append(
                TrackedHand(
                    hand_label=hand_label,
                    landmarks_px=lm_px,
                    fingertips=hand_tips,
                )
            )

        return observations, tracked_hands

    def close(self) -> None:
        """Release MediaPipe HandLandmarker resources."""
        if self._landmarker is not None:
            self._landmarker.close()
