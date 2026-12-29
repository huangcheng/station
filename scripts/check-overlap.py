"""Check simultaneous generated tones inside a decoded live playlist transition."""
import array
import math
import subprocess
import sys

audio = subprocess.check_output(["ffmpeg", "-v", "error", "-i", sys.argv[1], "-ac", "1",
                                 "-ar", "8000", "-f", "s16le", "-"])
pcm = array.array("h", audio)
if sys.byteorder != "little":
    pcm.byteswap()

# Windows of 50 ms contain an integer number of cycles of both test tones.
def power(window, hz):
    coefficient = 2 * math.cos(2 * math.pi * hz / 8000)
    a = b = 0
    for sample in window:
        a, b = sample + coefficient*a - b, a
    return a*a + b*b - coefficient*a*b


levels = [(power(pcm[i:i+400], 440), power(pcm[i:i+400], 880)) for i in range(0, len(pcm)-399, 400)]
first, second = (max(x) for x in zip(*levels))
overlap = [i for i, (a, b) in enumerate(levels) if a > first*0.05 and b > second*0.05]
if not any(i+1 in overlap and i+2 in overlap for i in overlap):
    sys.exit("Expected at least 150 ms of overlapping 440 and 880 Hz audio")
print("Both tones present in", len(overlap), "50 ms windows")
