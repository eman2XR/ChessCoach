"""Synthesizes the board's sound effects as 48 kHz mono WAV files.

Usage: python3 make_sounds.py <output directory>
"""
import sys
import wave
from pathlib import Path

import numpy as np

RATE = 48_000
rng = np.random.default_rng(7)


def silence(seconds):
    return np.zeros(int(RATE * seconds))


def tock(pitch=1.0, weight=1.0, brightness=1.0):
    """A felted piece set down on a wooden board: a short click and a few damped body resonances."""
    length = 0.12
    t = np.arange(int(RATE * length)) / RATE
    modes = [(520, 1.0, 0.035), (1050, 0.55, 0.022), (1800, 0.35 * brightness, 0.014), (2900, 0.18 * brightness, 0.008)]
    body = np.zeros_like(t)
    for frequency, amplitude, decay in modes:
        detune = 1 + rng.uniform(-0.02, 0.02)
        body += amplitude * np.sin(2 * np.pi * frequency * pitch * detune * t) * np.exp(-t / decay)
    noise = np.diff(rng.standard_normal(len(t) + 1)) * np.exp(-t / 0.0015) * 0.35 * brightness
    thump = 0.6 * weight * np.sin(2 * np.pi * 150 * pitch * t) * np.exp(-t / 0.018)
    attack = np.minimum(1, t / 0.0004)
    return (body + noise + thump) * attack


def clack(pitch=1.0, weight=1.0, brightness=1.0, hardness=1.0):
    """A hardwood piece set down on a hollow wooden board: a sharp contact click, the short bright ring of the
    piece, and the lower, rounder resonance of the board's box, with a hint of the table under it."""
    length = 0.16
    t = np.arange(int(RATE * length)) / RATE
    contact = np.diff(rng.standard_normal(len(t) + 1)) * np.exp(-t / (0.0006 / hardness)) * 0.9 * brightness
    piece_modes = [(2150, 0.55, 0.007), (3420, 0.38, 0.005), (4870, 0.22 * brightness, 0.0035), (6900, 0.12 * brightness, 0.0022)]
    board_modes = [(205, 0.55 * weight, 0.050), (335, 0.65, 0.038), (612, 0.55, 0.026), (980, 0.42, 0.018), (1460, 0.28, 0.012)]
    ring = np.zeros_like(t)
    for frequency, amplitude, decay in piece_modes:
        ring += amplitude * np.sin(2 * np.pi * frequency * pitch * (1 + rng.uniform(-0.03, 0.03)) * t + rng.uniform(0, 6.28)) * np.exp(-t / decay)
    box = np.zeros_like(t)
    for frequency, amplitude, decay in board_modes:
        box += amplitude * np.sin(2 * np.pi * frequency * (1 + rng.uniform(-0.015, 0.015)) * t) * np.exp(-t / decay)
    signal = contact + ring + 0.8 * box
    # Two faint early reflections from the table and the room.
    echo = np.zeros_like(signal)
    for delay, level in ((0.0085, 0.16), (0.0135, 0.09)):
        shift = int(RATE * delay)
        echo[shift:] += signal[:-shift] * level
    return (signal + echo) * np.minimum(1, t / 0.00015)


def wood_block(frequency, level=1.0):
    """A small wooden block struck once: a hollow, pitched knock."""
    t = np.arange(int(RATE * 0.22)) / RATE
    tone = np.sin(2 * np.pi * frequency * t) * np.exp(-t / 0.055)
    tone += 0.45 * np.sin(2 * np.pi * frequency * 2.72 * t) * np.exp(-t / 0.018)
    tone += 0.25 * np.sin(2 * np.pi * frequency * 4.95 * t) * np.exp(-t / 0.008)
    click = np.diff(rng.standard_normal(len(t) + 1)) * np.exp(-t / 0.0005) * 0.4
    return level * (tone + click) * np.minimum(1, t / 0.0003)


def bell(frequency, length=1.1, level=1.0):
    t = np.arange(int(RATE * length)) / RATE
    partials = [(1.0, 1.0, 0.9), (2.0, 0.35, 0.5), (2.76, 0.2, 0.3), (5.4, 0.06, 0.12)]
    tone = sum(a * np.sin(2 * np.pi * frequency * r * t) * np.exp(-t / d) for r, a, d in partials)
    return level * tone * np.minimum(1, t / 0.006)


def ping(frequency, level=1.0, length=0.35):
    """A short, bright alert: a struck tone with a fast attack and a quick decay, plus a little shimmer."""
    t = np.arange(int(RATE * length)) / RATE
    tone = np.sin(2 * np.pi * frequency * t) * np.exp(-t / 0.09)
    tone += 0.3 * np.sin(2 * np.pi * frequency * 2.01 * t) * np.exp(-t / 0.04)
    tone += 0.15 * np.sin(2 * np.pi * frequency * 3.0 * t) * np.exp(-t / 0.02)
    return level * tone * np.minimum(1, t / 0.002)


def mix(*parts):
    """Places (start seconds, signal) parts on one track."""
    end = max(start + len(signal) / RATE for start, signal in parts)
    track = np.zeros(int(RATE * end) + 1)
    for start, signal in parts:
        offset = int(RATE * start)
        track[offset:offset + len(signal)] += signal
    return track


def write(path, signal, peak_db):
    signal = signal / np.max(np.abs(signal)) * 10 ** (peak_db / 20)
    fade = min(len(signal), int(RATE * 0.01))
    signal[-fade:] *= np.linspace(1, 0, fade)
    data = (signal * 32767).astype(np.int16)
    with wave.open(str(path), "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(data.tobytes())


def main():
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    write(out / "move.wav", mix((0, tock())), -3)
    write(out / "capture.wav", mix((0, tock(pitch=1.25, weight=0.4, brightness=1.4) * 0.7), (0.085, tock(pitch=0.95, weight=1.3))), -2)
    write(out / "snap_back.wav", mix((0, tock(pitch=0.8, weight=0.8, brightness=0.6))), -12)
    write(out / "check.wav", mix((0, ping(1568.0)), (0.09, ping(2093.0, level=0.85)), (0.0, tock(pitch=1.1, weight=0.6) * 0.35)), -6)
    write(out / "game_over.wav", mix((0, bell(523.25)), (0.2, bell(659.25)), (0.4, bell(783.99, length=1.6))), -8)

    # The wooden set: hardwood on a hollow wooden board.
    write(out / "wood_move.wav", mix((0, clack())), -3)
    write(out / "wood_capture.wav", mix((0, clack(pitch=1.3, weight=0.3, brightness=1.3, hardness=1.4) * 0.6),
                                        (0.07, clack(pitch=1.15, weight=0.2, brightness=1.1) * 0.35),
                                        (0.16, clack(pitch=0.95, weight=1.3))), -2)
    write(out / "wood_snap_back.wav", mix((0, clack(pitch=0.85, weight=0.7, brightness=0.6, hardness=0.6))), -12)
    write(out / "wood_check.wav", mix((0, wood_block(880.0)), (0.11, wood_block(1174.0, level=0.9)), (0.0, clack(weight=0.5) * 0.3)), -6)
    write(out / "wood_game_over.wav", mix((0, wood_block(523.25)), (0.18, wood_block(659.25)), (0.36, wood_block(783.99)),
                                          (0.6, bell(523.25, length=1.4, level=0.5))), -8)


if __name__ == "__main__":
    main()
