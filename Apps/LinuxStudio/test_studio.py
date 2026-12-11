import os
from pathlib import Path
import tempfile
import threading
import time
import unittest
import uuid

from media import FFMPEG, probe, run
from studio import Studio


class StudioTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="Studio Test ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.frame = threading.Event()
        self.studio = Studio(root=self.root, send=self.receive)
        self.addCleanup(self.studio.close)

    def receive(self, event):
        if event["event"] == "frame" and event["dataUrl"].startswith("data:image/jpeg;base64,/9j/"):
            self.frame.set()

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_record_and_reopen(self):
        self.studio.handle(dict(nativeCommand="startRecording", mic=False, camera=False, systemAudio=False))
        time.sleep(1.3)
        path = self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"]
        self.assertTrue((Path(path)/"take.json").is_file())
        self.assertEqual(self.studio.engine(command="listTakes", root=str(self.root))[0]["directory"], path)
        self.assertGreater(float(probe(Path(path)/"screen.mp4")["format"]["duration"]), 1)

    def test_edit_and_export(self):
        path = self.root / "take-é"
        path.mkdir()
        run(FFMPEG + ["-f", "lavfi", "-i", "color=c=blue:s=320x180:r=30:d=3",
                      "-f", "lavfi", "-i", "color=c=red:s=160x90:r=30:d=3",
                      "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
                      "-map", "0:v", path/"screen.mp4", "-map", "1:v", path/"camera.mp4",
                      "-map", "2:a", path/"audio.m4a"])
        scene = self.studio.engine(command="applyPreset", preset="Camera Inset")
        cuts = [dict(id=str(uuid.uuid4()), start=.5, end=1.5, kind="manual", source="user", isEnabled=True)]
        self.studio.engine(command="saveProject", directory=str(path), scene=scene, cuts=cuts)
        style = dict(directory=str(path), canvasWidth=320, canvasHeight=180, exportFps=24,
                     screenX=0, screenY=0, screenW=1, screenH=1,
                     cameraX=.5, cameraY=.5, cameraW=.5, cameraH=.5,
                     cameraCornerRadius=24, shadowEnabled=True)
        result = self.studio.handle(dict(nativeCommand="openTakePlayback", **style))
        self.assertTrue(result["hasCamera"])
        self.assertGreater(max(result["peaks"]), .05)
        self.assertTrue(self.frame.wait(5))
        self.frame.clear()
        self.studio.handle(dict(nativeCommand="seekTake", timeSec=2))
        self.assertTrue(self.frame.wait(5))
        self.assertAlmostEqual(self.studio.timeline["editedDuration"], 2, places=1)
        events = [dict(startTime=i/100, peakStart=(i+.2)/100, peakEnd=(i+.6)/100,
                       endTime=(i+.9)/100, targetScale=1.65, centerX=.65, centerY=.6) for i in range(201)]
        self.studio.handle(dict(nativeCommand="exportTake", zoomEvents=events, **style))
        output = path/"export.mp4"
        info = probe(output)
        self.assertEqual([x["codec_name"] for x in info["streams"]], ["h264", "aac"])
        self.assertEqual(info["streams"][0]["r_frame_rate"], "24/1")
        self.assertAlmostEqual(float(info["format"]["duration"]), 2, delta=.08)
        image = run(FFMPEG + ["-i", output, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
        self.assertGreater(image[2], 220)
        self.assertGreater(image[(320*135+240)*3], 220)
        self.assertLess(image[(320*91+161)*3], 80)
        self.assertRaises(ValueError, self.studio.handle, dict(command="openTake", directory=str(path.parent.parent)))


if __name__ == "__main__":
    unittest.main()
