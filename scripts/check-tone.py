"""Require a generated test tone in a decoded segment of the captured audio."""
import array
import subprocess
import sys

pcm = subprocess.check_output(["ffmpeg", "-loglevel", "error", "-i", sys.argv[1],
                               "-ac", "1", "-ar", "8000", "-f", "s16le", "-"])
samples = array.array("h", pcm)
if sys.byteorder != "little":
    samples.byteswap()
tones = []
for offset in range(0, len(samples) - 3999, 4000):
    window = samples[offset:offset+4000]
    if max(window) < 200:
        continue
    tones.append(2 * sum(a < 0 <= b for a, b in zip(window, window[1:])))
print("Decoded frequencies (Hz per half second)", tones)
pos = 0
for tone in map(int, sys.argv[2:]):
    while pos < len(tones) and abs(tone - tones[pos]) > 12:
        pos += 1
    if pos == len(tones):
        sys.exit(f"Missing {tone} Hz tone")
    pos += 1
