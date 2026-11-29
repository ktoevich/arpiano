"""Low-latency polyphonic Audio Engine with preloaded synth & WAV samples."""

from __future__ import annotations

import logging
import os
from pathlib import Path
from typing import Dict, Optional

import numpy as np

from .keyboard import midi_to_frequency, midi_to_note_name

logger = logging.getLogger(__name__)

TIMBRES = ("piano", "epiano", "synth")
TIMBRE_LABELS = {
    "piano": "Grand Piano",
    "epiano": "Electric Piano",
    "synth": "Warm Synth",
}


def synthesize_note_pcm(
    frequency: float,
    timbre: str = "piano",
    duration: float = 2.0,
    sample_rate: int = 44100,
    pan: float = 0.0,
) -> np.ndarray:
    """Synthesize a stereo int16 PCM waveform for a piano/synth note.

    Args:
        frequency: Fundamental pitch in Hz.
        timbre: One of 'piano', 'epiano', 'synth'.
        duration: Sample length in seconds.
        sample_rate: Audio sampling rate in Hz.
        pan: Stereo pan from -1.0 (left) to +1.0 (right).

    Returns:
        NumPy array of shape (num_samples, 2) with dtype int16.
    """
    n_samples = int(duration * sample_rate)
    t = np.linspace(0.0, duration, n_samples, endpoint=False, dtype=np.float32)

    if timbre == "epiano":
        # Rhodes-inspired FM tine + warm fundamental body
        attack = np.minimum(t / 0.004, 1.0)
        body_env = np.exp(-t * 2.2)
        tine_env = np.exp(-t * 14.0)
        mod = 1.4 * tine_env * np.sin(2.0 * np.pi * (frequency * 7.0) * t)
        mono = (
            0.72 * body_env * np.sin(2.0 * np.pi * frequency * t + 0.35 * mod)
            + 0.22 * np.exp(-t * 3.5) * np.sin(2.0 * np.pi * frequency * 2.0 * t)
            + 0.12 * tine_env * np.sin(2.0 * np.pi * frequency * 4.0 * t)
        )
        tremolo = 1.0 - 0.10 * (0.5 * (1.0 - np.cos(2.0 * np.pi * 4.5 * t)))
        mono = mono * attack * tremolo
    elif timbre == "synth":
        # Detuned dual-oscillator warm synth pad/lead
        attack = np.minimum(t / 0.015, 1.0)
        decay = np.exp(-t * 1.4)
        detune = 0.0035
        osc1 = np.sin(2.0 * np.pi * frequency * (1.0 - detune) * t)
        osc2 = np.sin(2.0 * np.pi * frequency * (1.0 + detune) * t)
        harm2 = 0.35 * np.sin(2.0 * np.pi * frequency * 2.0 * t) * np.exp(-t * 2.2)
        harm3 = 0.15 * np.sin(2.0 * np.pi * frequency * 3.0 * t) * np.exp(-t * 3.0)
        sub = 0.20 * np.sin(2.0 * np.pi * (frequency * 0.5) * t)
        mono = (0.40 * (osc1 + osc2) + harm2 + harm3 + sub) * attack * decay
    else:
        # Acoustic piano approximation: stiff-string partials + hammer transient
        attack = np.minimum(t / 0.003, 1.0)
        # Higher notes decay faster naturally on a real piano
        pitch_decay = 1.6 + max(0.0, (frequency - 261.63) / 440.0) * 1.4
        inharmonicity = 0.00025
        harmonics = (
            (1, 1.00, 1.0),
            (2, 0.48, 1.5),
            (3, 0.26, 2.2),
            (4, 0.14, 3.0),
            (5, 0.08, 4.0),
            (6, 0.04, 5.2),
        )
        mono = np.zeros_like(t)
        for k, amp, decay_mult in harmonics:
            partial_freq = frequency * k * np.sqrt(1.0 + inharmonicity * k * k)
            if partial_freq >= sample_rate * 0.45:
                continue
            env = np.exp(-t * pitch_decay * decay_mult)
            mono += amp * env * np.sin(2.0 * np.pi * partial_freq * t)

        # Short hammer strike transient (~10 ms)
        hammer_env = np.exp(-t / 0.0035)
        hammer_tone = 0.18 * hammer_env * np.sin(2.0 * np.pi * min(frequency * 5.5, 3200.0) * t)
        mono = (mono + hammer_tone) * attack

    # Tail fade-out at end of buffer so buffer loop/end never clicks
    tail_len = min(int(0.05 * sample_rate), n_samples)
    if tail_len > 0:
        mono[-tail_len:] *= np.linspace(1.0, 0.0, tail_len, dtype=np.float32)

    peak = float(np.max(np.abs(mono)))
    if peak > 1e-6:
        mono = mono / peak * 0.85

    pan = float(np.clip(pan, -1.0, 1.0))
    left_gain = np.sqrt(0.5 * (1.0 - pan))
    right_gain = np.sqrt(0.5 * (1.0 + pan))
    stereo = np.empty((n_samples, 2), dtype=np.int16)
    stereo[:, 0] = np.clip(mono * left_gain * 32767.0, -32767, 32767).astype(np.int16)
    stereo[:, 1] = np.clip(mono * right_gain * 32767.0, -32767, 32767).astype(np.int16)
    return stereo


class AudioEngine:
    """Polyphonic, low-latency audio engine using preloaded pygame-ce buffers."""

    def __init__(
        self,
        sample_rate: int = 44100,
        buffer_size: int = 256,
        num_channels: int = 32,
        samples_dir: Optional[Path | str] = None,
        midi_range: tuple[int, int] = (36, 84),  # C2 to C6
        release_ms: int = 220,
        master_volume: float = 0.85,
        timbre: str = "piano",
        headless: bool = False,
    ) -> None:
        self.sample_rate = sample_rate
        self.buffer_size = buffer_size
        self.num_channels = num_channels
        self.samples_dir = Path(samples_dir) if samples_dir else None
        self.midi_range = midi_range
        self.release_ms = release_ms
        self.master_volume = float(np.clip(master_volume, 0.0, 1.0))
        self.timbre = timbre if timbre in TIMBRES else "piano"
        self.headless = headless

        self._mixer = None
        self._sounds: Dict[str, Dict[str, object]] = {t: {} for t in TIMBRES}
        self._active_channels: Dict[str, object] = {}
        self._click_sound: Optional[object] = None
        self.enabled = False

        self._init_mixer()
        self._preload_sounds()

    def _init_mixer(self) -> None:
        if self.headless:
            os.environ.setdefault("SDL_AUDIODRIVER", "dummy")

        import pygame

        try:
            if not pygame.mixer.get_init():
                pygame.mixer.pre_init(
                    frequency=self.sample_rate,
                    size=-16,
                    channels=2,
                    buffer=self.buffer_size,
                )
                pygame.mixer.init()
            pygame.mixer.set_num_channels(self.num_channels)
            self._mixer = pygame.mixer
            self._sndarray = pygame.sndarray
            self.enabled = True
        except pygame.error as exc:
            logger.warning("Audio mixer unavailable (%s); running muted.", exc)
            self.enabled = False

    def _preload_sounds(self) -> None:
        if not self.enabled or self._mixer is None:
            return

        lo, hi = self.midi_range
        span = max(1, hi - lo)
        for timbre in TIMBRES:
            for midi in range(lo, hi + 1):
                name = midi_to_note_name(midi)
                wav_path = (
                    self.samples_dir / timbre / f"{name}.wav"
                    if self.samples_dir is not None
                    else None
                )
                if wav_path is not None and wav_path.is_file():
                    self._sounds[timbre][name] = self._mixer.Sound(str(wav_path))
                    continue

                pan = ((midi - lo) / span) * 1.2 - 0.6  # Subtle left-to-right stereo image
                pcm = synthesize_note_pcm(
                    frequency=midi_to_frequency(midi),
                    timbre=timbre,
                    duration=2.0,
                    sample_rate=self.sample_rate,
                    pan=pan,
                )
                self._sounds[timbre][name] = self._sndarray.make_sound(pcm)

        # Short metronome / calibration click
        n_click = int(0.035 * self.sample_rate)
        t_c = np.linspace(0.0, 0.035, n_click, endpoint=False, dtype=np.float32)
        click_mono = 0.7 * np.exp(-t_c * 140.0) * np.sin(2.0 * np.pi * 1100.0 * t_c)
        click_pcm = np.repeat(
            np.clip(click_mono * 32767.0, -32767, 32767).astype(np.int16)[:, None],
            2,
            axis=1,
        )
        self._click_sound = self._sndarray.make_sound(click_pcm)

    def set_timbre(self, timbre: str) -> str:
        """Switch active instrument timbre and return the active timbre name."""
        if timbre in TIMBRES:
            self.timbre = timbre
        return self.timbre

    def cycle_timbre(self) -> str:
        """Cycle to the next available instrument timbre."""
        idx = TIMBRES.index(self.timbre)
        self.timbre = TIMBRES[(idx + 1) % len(TIMBRES)]
        return self.timbre

    def set_volume(self, volume: float) -> float:
        """Set master volume in [0.0, 1.0]."""
        self.master_volume = float(np.clip(volume, 0.0, 1.0))
        return self.master_volume

    def note_on(self, note_name: str, velocity: float = 0.8) -> bool:
        """Trigger a preloaded note immediately with velocity-scaled gain."""
        if not self.enabled or self._mixer is None:
            return False

        sound = self._sounds.get(self.timbre, {}).get(note_name)
        if sound is None:
            return False

        # Smoothly release any previous instance of this exact note so re-strikes stay crisp
        prev_ch = self._active_channels.get(note_name)
        if prev_ch is not None and prev_ch.get_busy():
            prev_ch.fadeout(45)

        ch = self._mixer.find_channel(force=True)
        if ch is None:
            return False

        gain = float(np.clip(velocity, 0.15, 1.0)) * self.master_volume
        ch.set_volume(gain)
        ch.play(sound)
        self._active_channels[note_name] = ch
        return True

    def note_off(self, note_name: str) -> None:
        """Release a note smoothly using configured release envelope."""
        ch = self._active_channels.pop(note_name, None)
        if ch is not None and ch.get_busy():
            ch.fadeout(self.release_ms)

    def play_click(self, volume: float = 0.5) -> None:
        """Play a short UI/metronome click sound."""
        if not self.enabled or self._mixer is None or self._click_sound is None:
            return
        ch = self._mixer.find_channel(force=True)
        if ch is not None:
            ch.set_volume(float(np.clip(volume, 0.0, 1.0)) * self.master_volume)
            ch.play(self._click_sound)

    def stop_all(self) -> None:
        """Fade out all currently ringing notes."""
        if self.enabled and self._mixer is not None:
            self._mixer.fadeout(80)
        self._active_channels.clear()

    def close(self) -> None:
        """Release mixer resources."""
        self.stop_all()
        if self.enabled and self._mixer is not None:
            self._mixer.quit()
        self.enabled = False
