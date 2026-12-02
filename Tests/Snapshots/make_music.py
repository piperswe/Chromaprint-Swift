"""Render the original, integer-only stereo music fixture used by the snapshots."""
from array import array
from pathlib import Path
import sys
import wave

RATE = 22050
NOTES = [220, 277, 330, 415, 247, 311, 370, 466, 196, 247, 294, 370, 165, 208, 247, 311]


def triangle(phase):
    return 2 * abs((phase % RATE) * 2 - RATE) - RATE


def render():
    pcm = array("h")
    noise = 1
    step_size = RATE // 4
    for i in range(18 * RATE):
        # A silent lead-in exercises the algorithm-4 gate.
        if i < RATE:
            pcm.extend((0, 0))
            continue
        beat, t = divmod(i - RATE, step_size)
        freq = NOTES[beat % len(NOTES)]
        envelope = step_size - t
        lead = triangle(freq * t) * envelope // (3 * step_size)
        bass = triangle((freq // 2) * i) // 4
        harmony = triangle((freq * 3 // 2) * t) * envelope // (5 * step_size)
        noise = (1664525 * noise + 1013904223) & 0xffffffff
        hat = ((noise >> 16) - 32768) * max(0, 700 - t) // 5600
        pcm.extend((lead + bass + hat, bass + harmony - hat))
    if sys.byteorder == "big":
        pcm.byteswap()
    return pcm.tobytes()


if __name__ == "__main__":
    path = Path(__file__).resolve().parents[1] / "ChromaprintTests/Fixtures/arpeggio.wav"
    with wave.open(str(path), "wb") as wav:
        wav.setparams((2, 2, RATE, 0, "NONE", "not compressed"))
        wav.writeframes(render())
