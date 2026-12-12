import subprocess
import tempfile
import unittest
from pathlib import Path

from media import FFMPEG, render_args


class RenderTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="BlitzRecorder Render ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.video = self.root / "source.mp4"
        filters = "color=white:size=128x72:duration=1:rate=24,drawbox=x=64:y=0:w=64:h=72:c=red:t=fill"
        subprocess.run(FFMPEG + ["-f", "lavfi", "-i", filters, "-c:v", "libx264", str(self.video)], check=True)
        self.style = dict(
            canvasWidth=128,
            canvasHeight=72,
            exportFps=24,
            screenEnabled=True,
            screenX=0,
            screenY=0,
            screenW=1,
            screenH=1,
        )
        self.timeline = dict(takeDuration=1.0, editedDuration=1.0, removedRanges=[])

    def pixels(self):
        args = render_args(take={"screenPath": str(self.video)}, style=self.style, timeline=self.timeline)
        path = self.root / "edit.mp4"
        subprocess.run([*args, "-y", str(path)], check=True)
        data = subprocess.check_output(FFMPEG + ["-i", str(path), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
        self.assertEqual(len(data), 24 * 128 * 72 * 3)

        def at(*, frame, x, y=36):
            index = ((frame * 72 + y) * 128 + x) * 3
            return list(data[index : index + 3])

        return at

    def test_timed_source_mask_tracks_the_crop(self):
        self.style["screenUV"] = dict(x=0, y=0, width=0.5, height=1)
        self.style["masks"] = [
            dict(source="screen", x=0.25, y=0.25, width=0.25, height=0.5, start=0.25, end=0.75),
            dict(source="camera", x=0, y=0, width=1, height=1),
            dict(x=0.1, y=0, width=0.1, height=1),
        ]
        at = self.pixels()
        self.assertGreater(min(at(frame=5, x=96)), 240)
        self.assertLess(max(at(frame=6, x=96)), 10)
        self.assertGreater(min(at(frame=10, x=40)), 240)
        self.assertLess(max(at(frame=17, x=96)), 10)
        self.assertGreater(min(at(frame=18, x=96)), 240)
        self.assertLess(max(at(frame=23, x=18)), 10)

    def test_blur_and_opacity(self):
        self.style["screenOpacity"] = 0.5
        self.style["masks"] = [dict(source="screen", style="blur", x=0.25, y=0, width=0.5, height=1, start=0.5)]
        at = self.pixels()
        self.assertTrue(115 < min(at(frame=0, x=20)) < 142)
        self.assertLess(at(frame=11, x=72)[1], 10)
        self.assertGreater(at(frame=12, x=72)[1], 20)
        self.assertLess(at(frame=12, x=120)[1], 10)
