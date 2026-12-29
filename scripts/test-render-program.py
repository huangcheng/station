import array
import math
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest


class RenderTest(unittest.TestCase):
    def test_identification_intervals(self):
        sequence = runpy.run_path(str(Path(__file__).with_name("render-program.py")))["sequence"]
        self.assertEqual(sequence(["a", "b", "c"], "id", 2, "news"), ["news", "id", "a", "b", "id", "c"])
        self.assertEqual(sequence(["a", "b"]), ["a", "b"])
        with self.assertRaises(ValueError):
            sequence(["a"], "id", 0)

    def test_program_audio(self):
        render = runpy.run_path(str(Path(__file__).with_name("render-program.py")))["render"]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files = []
            for frequency, gain in [(440, 0.1), (660, 0.5), (880, 1.0)]:
                path = root / f"{frequency}.wav"
                subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                                f"sine=frequency={frequency}:duration=6", "-af", f"volume={gain}",
                                str(path)], check=True)
                files.append(path)
            output = root / "show.flac"
            render(files, output, 1, "Generated program")
            pcm = array.array("h", subprocess.check_output([
                "ffmpeg", "-v", "error", "-i", str(output), "-ac", "1", "-ar", "8000", "-f", "s16le", "-"]))
            self.assertAlmostEqual(len(pcm)/8000, 16, delta=0.05)
            levels = []
            for second, hz in [(2, 440), (7, 660), (12, 880)]:
                segment = pcm[second*8000:(second+1)*8000]
                crossings = sum(a < 0 <= b for a, b in zip(segment, segment[1:]))
                self.assertAlmostEqual(crossings, hz, delta=3)
                levels.append(math.sqrt(sum(x*x for x in segment)/len(segment)))
            self.assertLess(20*math.log10(max(levels)/min(levels)), 2)
            for second in (5.5, 10.5):
                middle = int(8000*second)
                self.assertGreater(max(pcm[middle-400:middle+400]), 500)


if __name__ == "__main__":
    unittest.main()
