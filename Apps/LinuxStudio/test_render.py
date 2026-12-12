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

    def test_background_changes_on_exact_frames(self):
        canvas = dict(self.style, screenX=0.25, screenW=0.5)
        self.style["segments"] = [
            dict(time=0, style=dict(canvas, backgroundStyle=40)),
            dict(time=0.25, style=dict(canvas, backgroundStyle=-1 - 0x11CC22)),
            dict(time=0.75, style=dict(canvas, backgroundStyle=40)),
        ]
        at = self.pixels()
        for frame in (0, 5, 18, 23):
            red, green, blue = at(frame=frame, x=1, y=1)
            self.assertGreater(blue, red + 110)
            self.assertGreater(green, 60)
        for frame in (6, 12, 17):
            red, green, blue = at(frame=frame, x=1, y=1)
            self.assertGreater(green, max(red, blue) + 145)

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

    def test_monitor_speed_and_volume_are_preview_only(self):
        audio = self.root / "mic.wav"
        subprocess.run(
            FFMPEG + ["-f", "lavfi", "-i", "sine=frequency=440:duration=1:sample_rate=48000", str(audio)],
            check=True,
        )
        args = dict(
            take={"screenPath": str(self.video), "microphonePath": str(audio)},
            style=self.style,
            timeline=self.timeline,
        )
        muted = render_args(**args, preview=True, speed=2, monitor=0)
        self.assertNotIn(str(audio), muted)
        self.assertIn("realtime=speed=2", muted[muted.index("-filter_complex") + 1])
        self.assertEqual(render_args(**args, speed=2, monitor=0), render_args(**args))
        test = render_args(**args, preview=True, speed=2, monitor=0.25)
        test = test[: test.index("[video]") + 1] + [
            "-f",
            "null",
            "-",
            "-map",
            "[audio]",
            "-ac",
            "1",
            "-f",
            "s16le",
            "pipe:1",
        ]
        samples = memoryview(subprocess.check_output(test)).cast("h")
        self.assertTrue(23000 <= len(samples) <= 25000)
        self.assertTrue(950 <= max(samples) <= 1100)
        crossings = sum(a < 0 <= b for a, b in zip(samples, samples[1:]))
        self.assertTrue(209 < crossings < 232)

    def test_blur_and_opacity(self):
        self.style["screenOpacity"] = 0.5
        self.style["masks"] = [dict(source="screen", style="blur", x=0.25, y=0, width=0.5, height=1, start=0.5)]
        at = self.pixels()
        self.assertTrue(115 < min(at(frame=0, x=20)) < 142)
        self.assertLess(at(frame=11, x=72)[1], 10)
        self.assertGreater(at(frame=12, x=72)[1], 20)
        self.assertLess(at(frame=12, x=120)[1], 10)
