import base64
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

from library import import_video
from media import FFMPEG, Capture, probe, run
from studio import Studio


def tone(source):
    return FFMPEG + ["-re", "-f", "lavfi", "-i", source, "-af", "pan=stereo|c0=c0|c1=c0", "-f", "s16le", "-"]


def interrupt_fixture(root):
    studio = Studio(root=Path(root), send=lambda event: None)
    scene = studio.engine(command="applyPreset", preset="Screen Fullscreen", layout="Shorts 9:16")
    scene.update(canvasWidth=180, canvasHeight=320, canvasPadding=0.07)
    streams = {
        "screen.mp4": ["-re", "-f", "lavfi", "-i", "color=red:size=160x90:rate=15"],
        "audio.m4a": tone("sine=frequency=440:sample_rate=48000"),
    }
    with patch("media.source_args", return_value=streams):
        studio.handle(dict(nativeCommand="startRecording", scene=scene, screen="", fps=15))
        while studio.capture.elapsed() < 0.8:
            time.sleep(0.05)
        studio.handle(dict(nativeCommand="pauseRecording"))
        streams["screen.mp4"][-1] = "color=blue:size=160x90:rate=15"
        studio.handle(dict(nativeCommand="pauseRecording"))
        while studio.capture.part.elapsed < 0.25:
            time.sleep(0.05)
        studio.handle(
            dict(nativeCommand="switchScene", layout={"pauseMessage": "Back soon", "backdrop": "electric"})
        )
        while studio.capture.part.elapsed < 1.6:
            time.sleep(0.05)
        print(studio.capture.part.process.pid, flush=True)
        time.sleep(20)


class StudioTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="Studio Test ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.frame = threading.Event()
        self.seconds = 0
        self.studio = Studio(root=self.root, send=self.receive)
        self.addCleanup(self.studio.close)

    def receive(self, event):
        if event["event"] == "recordingTime":
            self.seconds = event["seconds"]
        if event["event"] == "frame" and event["dataUrl"].startswith("data:image/jpeg;base64,/9j/"):
            self.frame.set()

    def test_camera_controls_use_only_the_connected_device(self):
        request = dict(nativeCommand="cameraControls", deviceId="/dev/video2", fps=60)
        with patch("sources.cameras_available", return_value=[dict(id="/dev/video2")]):
            with patch(
                "sources.query", side_effect=['[{"key":"exposure","value":35}]', "mjpeg 1920 1080 60 1 12441600"]
            ) as query:
                result = self.studio.handle(dict(request, key="exposure", value=35))
                self.assertEqual(result["controls"][0]["value"], 35)
                self.assertEqual((result["width"], result["height"]), (1920, 1080))
                self.assertEqual(
                    query.call_args_list[0].args[0][1:], ["/dev/video2", "--controls", "exposure", "35"]
                )
            with patch("sources.query") as query:
                for invalid in [
                    dict(deviceId="/dev/video1"),
                    dict(deviceId="/dev/video2/../video1"),
                    dict(key="focus", value=0.1),
                    dict(key="focus"),
                    dict(value=1),
                ]:
                    with self.assertRaises(ValueError):
                        self.studio.handle(dict(request, **invalid))
                query.assert_not_called()

    def wait_for_media(self, seconds):
        deadline = time.monotonic() + 12
        while self.seconds < seconds:
            if time.monotonic() >= deadline:
                self.fail(f"Only {self.seconds:.2f} seconds recorded, expected {seconds}")
            time.sleep(0.05)

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_recording_shortcuts_toggle_without_losing_stop(self):
        from queue import Queue

        from Xlib import XK, X, display
        from Xlib.ext import xtest

        from sources import RecordingShortcuts

        events = Queue()
        connection = display.Display()
        self.addCleanup(connection.close)
        shortcut = RecordingShortcuts(events.put)
        self.addCleanup(shortcut.close)
        self.assertTrue(shortcut.ready.wait(3))
        for keys, expected in [(("Alt_L", "h"), "toggleControls"), (("Shift_L", "r"), "stopShortcut")]:
            codes = [connection.keysym_to_keycode(XK.string_to_keysym(k)) for k in ("Control_L", *keys)]
            for code in codes:
                xtest.fake_input(connection, X.KeyPress, code)
            for code in reversed(codes):
                xtest.fake_input(connection, X.KeyRelease, code)
            connection.sync()
            self.assertEqual(events.get(timeout=3)["event"], expected)

    def test_camera_selection_uses_hardware_size_and_fractional_rate(self):
        from sources import camera_format, source_args

        request = dict(screen="", camera="/dev/video12", fps=30)
        with patch("sources.query", return_value="mjpeg 3840 2160 30000 1001 24883200") as query:
            mode = camera_format(request, preview=False)
        self.assertEqual(query.call_args.args[0][1:], ["/dev/video12", "30", "0"])
        self.assertEqual(mode["bitrate"], 24883200)
        options = source_args(request, camera_modes={"camera.mp4": mode})["camera.mp4"]
        self.assertEqual(
            options,
            [
                "-f",
                "v4l2",
                "-input_format",
                "mjpeg",
                "-video_size",
                "3840x2160",
                "-framerate",
                "30000/1001",
                "-i",
                "/dev/video12",
            ],
        )
        with patch("sources.query", return_value=""):
            mode = camera_format(request, preview=True)
            self.assertIsNone(mode)
            self.assertEqual(
                source_args(request, camera_modes={"camera.mp4": mode})["camera.mp4"],
                ["-f", "v4l2", "-i", "/dev/video12"],
            )
        with self.assertRaises(ValueError):
            camera_format(dict(camera="/dev/video0/../file"), preview=False)

    @unittest.skipUnless(sys.platform == "linux", "requires the packaged Linux capture process")
    def test_interrupted_capture_recovers_scene_pause_and_sound_once(self):
        import select

        command = [
            sys.executable,
            "-c",
            "import sys,test_studio; test_studio.interrupt_fixture(sys.argv[1])",
            str(self.root),
        ]
        with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
            try:
                self.assertTrue(select.select([process.stdout], [], [], 25)[0], "Recording was never ready")
                encoder = int(process.stdout.readline())
                self.assertEqual(self.studio.handle(dict(nativeCommand="recoverRecordings"))["items"], [])
            finally:
                process.kill()
                process.wait(timeout=5)
        for _ in range(75):
            status = Path(f"/proc/{encoder}/stat")
            if not status.exists():
                break
            try:
                if status.read_text().split()[2] == "Z":
                    break
            except FileNotFoundError:
                break
            time.sleep(0.08)
        else:
            os.kill(encoder, 9)
            self.fail("The encoder kept capturing after the recorder exited")
        original = next(self.root.glob("take-*"))
        raw = next(original.glob("take-*/screen.mp4"))
        with raw.open("ab") as stream:
            stream.write(b"\x00\x00\x14\x00moofpartial")
        before = raw.read_bytes()
        result = self.studio.handle(dict(nativeCommand="recoverRecordings"))["items"]
        self.assertEqual(len(result), 1)
        self.assertNotIn("error", result[0])
        self.assertEqual(raw.read_bytes(), before)
        folder = Path(result[0]["directory"])
        self.assertNotEqual(folder, original)
        self.assertGreater(float(probe(folder / "audio.m4a")["format"]["duration"]), 1.5)
        data = run(
            FFMPEG + ["-i", folder / "screen.mp4", "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
        )
        self.assertGreater(len(data), 3 * 23)
        self.assertGreater(data[0], 200)
        self.assertGreater(data[-1], 200)
        opened = self.studio.handle(dict(command="openTake", directory=str(folder)))["take"]
        self.assertEqual(opened["scene"]["canvasWidth"], 180)
        self.assertEqual(opened["title"], "Recovered recording")
        metadata = self.studio.handle(dict(nativeCommand="metadata", directory=str(folder)))
        self.assertEqual(metadata["extras"]["segments"][0]["layout"]["pauseMessage"], "Back soon")
        self.assertEqual(self.studio.handle(dict(nativeCommand="recoverRecordings"))["items"], [])
        self.assertEqual(len(self.studio.handle(dict(command="desktopLibrary"))["items"]), 1)

    def test_two_cameras_survive_pause_and_save_their_own_frames(self):
        from sources import source_args

        selected = dict(screen="", camera="/dev/video12", extraCameraIds=["/dev/video4"])
        options = source_args(selected, camera_modes={"camera-2.mp4": dict(options=["-video_size", "320x180"])})
        self.assertEqual(options["camera-2.mp4"][-3:], ["320x180", "-i", "/dev/video4"])
        for bad in (["/dev/video12"], ["/dev/video2", "/dev/video2"], ["/tmp/file"]):
            with self.assertRaises(ValueError):
                source_args(dict(selected, extraCameraIds=bad))
        sources = {
            "camera.mp4": ["-re", "-f", "lavfi", "-i", "color=red:size=128x72:rate=15"],
            "camera-2.mp4": ["-re", "-f", "lavfi", "-i", "color=blue:size=96x96:rate=15"],
        }
        with patch("media.source_args", return_value=sources), patch("media.camera_format", return_value=None):
            self.studio.handle(dict(nativeCommand="startRecording", fps=15, **selected))
            self.wait_for_media(0.5)
            self.studio.handle(dict(nativeCommand="pauseRecording"))
            self.studio.handle(dict(nativeCommand="pauseRecording"))
            self.wait_for_media(self.studio.capture.completed + 0.5)
            directory = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"])
        manifest = json.loads((directory / "project.blitzrecorder.json").read_text())
        self.assertEqual({source["role"] for source in manifest["sources"]}, {"camera", "camera-2"})
        for key, channel in [("camera", 0), ("camera-2", 2)]:
            data = run(
                FFMPEG
                + ["-i", directory / f"{key}.mp4", "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
            )
            self.assertGreaterEqual(len(data), 3 * 14)
            self.assertGreater(min(data[channel::3]), 225)
            self.assertLess(max(data[(2 - channel) :: 3]), 20)

    def test_two_microphones_record_isolated_sources_and_a_mix_after_pause(self):
        import array
        import math

        from sources import source_args

        selected = dict(screen="", camera="/dev/video12", mic="desk", extraMicrophoneIds=["guest"])
        options = source_args(selected)
        self.assertEqual(options["microphone-1.m4a"][-1], "desk")
        self.assertEqual(options["microphone-2.m4a"][-1], "guest")
        with self.assertRaises(ValueError):
            source_args(dict(selected, extraMicrophoneIds=["desk"]))
        sources = {
            "camera.mp4": ["-re", "-f", "lavfi", "-i", "color=size=128x72:rate=15"],
            "microphone-1.m4a": tone("sine=frequency=440:sample_rate=48000"),
            "microphone-2.m4a": tone("sine=frequency=880:sample_rate=48000"),
        }
        with patch("media.source_args", return_value=sources), patch("media.camera_format", return_value=None):
            self.studio.handle(dict(nativeCommand="startRecording", fps=15, **selected))
            self.wait_for_media(0.7)
            self.studio.handle(dict(nativeCommand="pauseRecording"))
            self.studio.handle(dict(nativeCommand="pauseRecording"))
            self.wait_for_media(self.studio.capture.completed + 0.7)
            directory = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"])
        manifest = json.loads((directory / "project.blitzrecorder.json").read_text())
        self.assertEqual(
            {source["role"] for source in manifest["sources"]},
            {"camera", "microphone", "microphone-1", "microphone-2"},
        )
        for stem, wanted in (("microphone-1", {440}), ("microphone-2", {880}), ("audio", {440, 880})):
            samples = array.array(
                "h",
                run(FFMPEG + ["-i", directory / f"{stem}.m4a", "-ac", "1", "-ar", "48000", "-f", "s16le", "-"]),
            )
            self.assertGreater(len(samples), 1.25 * 48000)
            self.assertAlmostEqual(
                float(probe(directory / f"{stem}.m4a")["format"]["duration"]),
                float(probe(directory / "camera.mp4")["format"]["duration"]),
                delta=0.005,
            )
            for segment in [samples[4800:24000], samples[-24000:-4800]]:
                for frequency in [440, 880]:
                    pitch = 2 * math.pi * frequency / 48000
                    amplitude = math.hypot(
                        *(
                            sum(value * fn(i * pitch) for i, value in enumerate(segment))
                            for fn in (math.sin, math.cos)
                        )
                    ) / len(segment)
                    self.assertEqual(amplitude > 500, frequency in wanted, (stem, frequency, amplitude))

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_pulse_microphones_and_system_audio(self):
        import shutil

        from sources import devices

        if not shutil.which("pulseaudio"):
            self.skipTest("An isolated PulseAudio server is required")
        with tempfile.TemporaryDirectory(prefix="br-pulse-") as root:
            with patch.dict(os.environ, {"PULSE_SERVER": f"unix:{root}/audio", "XDG_RUNTIME_DIR": root}):
                pulse = subprocess.Popen(
                    [
                        "pulseaudio",
                        "-n",
                        "--daemonize=no",
                        "--use-pid-file=no",
                        "--exit-idle-time=-1",
                        "-L",
                        f"module-native-protocol-unix socket={root}/audio auth-anonymous=yes",
                        "-L",
                        "module-sine-source source_name=first rate=48000 frequency=440",
                        "-L",
                        "module-sine-source source_name=second rate=48000 frequency=880",
                        "-L",
                        "module-null-sink sink_name=computer rate=48000",
                        "-L",
                        "module-sine sink=computer frequency=220",
                    ],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.PIPE,
                )
                try:
                    deadline = time.monotonic() + 8
                    while (
                        pulse.poll() is None
                        and not Path(root, "audio").is_socket()
                        and time.monotonic() < deadline
                    ):
                        time.sleep(0.1)
                    if pulse.poll() is not None:
                        self.fail(pulse.stderr.read().decode()[-400:])
                    available = devices()
                    self.assertEqual({entry["id"] for entry in available["mic"]}, {"first", "second"})
                    self.assertEqual(available["systemAudio"][0]["id"], "computer.monitor")
                    self.studio.handle(
                        dict(
                            nativeCommand="startRecording",
                            screen="desktop",
                            camera=False,
                            mic="first",
                            extraMicrophoneIds=["second"],
                            systemAudio="computer.monitor",
                            liveNotes=True,
                            fps=24,
                        )
                    )
                    self.wait_for_media(1.6)
                    tap = self.studio.capture.audio.live
                    packets = tap.drain()
                    self.assertEqual({packet["source"] for packet in packets}, {"microphone", "systemAudio"})
                    for packet in packets:
                        self.assertEqual(packet["start"], 0)
                        self.assertGreater(max(memoryview(base64.b64decode(packet["pcm"])).cast("h")), 100)
                    received = len(base64.b64decode(packets[0]["pcm"])) / 192000
                    self.assertEqual(self.studio.handle(dict(nativeCommand="liveScreen")), {})
                    self.wait_for_media(received + 0.25)
                    directory = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"])
                    tail = tap.drain()
                    self.assertEqual(len(tail), 2)
                    for packet in tail:
                        self.assertAlmostEqual(packet["start"], received)
                        self.assertAlmostEqual(
                            received + len(base64.b64decode(packet["pcm"])) / 192000,
                            float(probe(directory / "screen.mp4")["format"]["duration"]),
                            delta=0.005,
                        )
                    self.assertEqual(len(tap.drain()), 0)
                    manifest = json.loads((directory / "project.blitzrecorder.json").read_text())
                    self.assertEqual(
                        {item["role"] for item in manifest["sources"]},
                        {"screen", "microphone", "microphone-1", "microphone-2", "systemAudio"},
                    )
                    duration = float(probe(directory / "screen.mp4")["format"]["duration"])
                    self.assertGreater(duration, 1.5)
                    for file in ("audio", "microphone-1", "microphone-2", "system-audio"):
                        audio = directory / f"{file}.m4a"
                        self.assertAlmostEqual(float(probe(audio)["format"]["duration"]), duration, delta=0.005)
                        data = run(FFMPEG + ["-i", audio, "-ac", "1", "-ar", "48000", "-f", "s16le", "-"])
                        self.assertGreater(max(memoryview(data).cast("h")), 500)
                finally:
                    if pulse.poll() is None:
                        pulse.terminate()
                    pulse.wait(timeout=5)
                    pulse.stderr.close()

    def test_microphone_meter_follows_recorded_samples(self):
        sources = {
            "screen.mp4": ["-re", "-f", "lavfi", "-i", "color=size=128x72:rate=15"],
            "audio.m4a": tone("sine=frequency=440:sample_rate=48000:duration=1,apad"),
        }
        samples = []
        with patch("media.source_args", return_value=sources):
            capture = Capture(
                root=self.root, request=dict(screen="", fps=15, mic=True), portal=None, send=samples.append
            )
            try:
                limit = time.monotonic() + 8
                while capture.elapsed() < 1.8 and time.monotonic() < limit:
                    time.sleep(0.05)
            finally:
                capture.finish()
        self.assertGreaterEqual(capture.completed, 1.7)
        self.assertAlmostEqual(max(point["micPeak"] for point in samples), 0.125, delta=0.005)
        self.assertEqual(samples[-1]["micPeak"], 0)
        self.assertGreater(float(probe(capture.directory / "audio.m4a")["format"]["duration"]), 1.6)

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_record_and_reopen(self):
        self.studio.handle(dict(nativeCommand="startRecording", mic=False, camera=False, systemAudio=False))
        self.wait_for_media(1.3)
        path = self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"]
        self.assertTrue((Path(path) / "take.json").is_file())
        self.assertEqual(self.studio.engine(command="listTakes", root=str(self.root))[0]["directory"], path)
        self.assertGreater(float(probe(Path(path) / "screen.mp4")["format"]["duration"]), 1)

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_switch_windows_with_hidden_surfaces_and_resize(self):
        from Xlib import X, Xatom, display

        connection = display.Display()
        self.addCleanup(connection.close)
        root = connection.screen().root

        def panel(*, name, color, width, height, pid):
            window = root.create_window(
                0,
                0,
                width,
                height,
                0,
                connection.screen().root_depth,
                X.InputOutput,
                X.CopyFromParent,
                background_pixel=color,
            )
            window.set_wm_name(name)
            window.change_property(connection.intern_atom("_NET_WM_PID"), Xatom.CARDINAL, 32, [pid])
            window.map()
            return window

        def activate(window):
            root.change_property(connection.intern_atom("_NET_ACTIVE_WINDOW"), Xatom.WINDOW, 32, [window.id])
            connection.sync()

        green = panel(name="First source", color=0x13DE2A, width=320, height=180, pid=81231)
        blue = panel(name="Next source", color=0x1616EE, width=180, height=240, pid=81232)
        other = panel(name="Unrelated", color=0xEE1513, width=600, height=440, pid=os.getpid())
        root.change_property(
            connection.intern_atom("_NET_CLIENT_LIST_STACKING"), Xatom.WINDOW, 32, [green.id, blue.id, other.id]
        )
        activate(green)
        self.studio.window_id = other.id
        handle = self.studio.handle
        handle(
            dict(
                nativeCommand="startRecording",
                screen=f"window:{green.id}",
                camera=False,
                mic=False,
                systemAudio=False,
                fps=30,
            )
        )
        self.wait_for_media(0.65)
        focused = dict(nativeCommand="recordingWindows", focused=True)
        self.assertEqual(handle(focused)["windows"][0]["id"], f"window:{green.id}")
        activate(other)
        self.assertEqual(handle(focused)["windows"], [])
        alternate = dict(nativeCommand="switchWindow", screen=f"window:{blue.id}", owner="81232", follow=True)
        with self.assertRaises(ValueError):
            handle(alternate)
        activate(blue)
        self.assertEqual(handle(focused)["windows"][0]["label"], "Next source")
        with self.assertRaises(ValueError):
            handle(dict(alternate, owner="9"))
        self.assertEqual(handle(alternate)["id"], f"window:{blue.id}")
        self.wait_for_media(self.seconds + 0.8)
        handle(dict(nativeCommand="pauseRecording"))
        self.assertFalse(handle(focused)["windows"])
        handle(dict(nativeCommand="pauseRecording"))
        self.wait_for_media(self.seconds + 0.65)
        folder = Path(handle(dict(nativeCommand="stopRecording"))["takeDir"])
        video = folder / "screen.mp4"
        stream = probe(video)["streams"][0]
        self.assertEqual((stream["width"], stream["height"]), (320, 180))
        frames = subprocess.check_output(
            FFMPEG + ["-i", video, "-vf", "fps=8,scale=16:10", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
        )
        self.assertGreater(len(frames), 11 * 480)
        colors = [tuple(frames[i + 264 : i + 267]) for i in range(0, len(frames), 480)]
        self.assertGreater(colors[1][1], 160)
        self.assertGreater(colors[-2][2], 160)
        self.assertTrue(all(red < 100 for red, _, _ in colors))
        self.assertLess(max(frames[-480 + 240 : -480 + 243]), 85)
        self.assertTrue((folder / "cursor-track.json").exists())

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_recorder_is_excluded_from_saved_display_even_after_pause(self):
        from Xlib import X, display

        connection = display.Display()
        self.addCleanup(connection.close)
        root = connection.screen().root

        def panel(color):
            window = root.create_window(
                0,
                0,
                320,
                180,
                0,
                connection.screen().root_depth,
                X.InputOutput,
                X.CopyFromParent,
                background_pixel=color,
            )
            window.map()
            connection.sync()
            return window

        scene = panel(0x10DB21)
        recorder = panel(0xEC1315)
        self.studio.window_id = recorder.id
        self.studio.handle(
            dict(
                nativeCommand="startRecording",
                screen="desktop",
                camera=False,
                mic=False,
                systemAudio=False,
                fps=30,
                region=dict(x=0, y=0, width=320, height=180, sourceWidth=640, sourceHeight=480),
            )
        )
        self.wait_for_media(0.7)
        self.studio.handle(dict(nativeCommand="pauseRecording"))
        scene.change_attributes(background_pixel=0x203CE0)
        scene.clear_area()
        connection.sync()
        self.studio.handle(dict(nativeCommand="pauseRecording"))
        self.wait_for_media(1.7)
        path = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"]) / "screen.mp4"
        stream = probe(path)["streams"][0]
        self.assertEqual(stream["r_frame_rate"], "30/1")
        self.assertEqual((stream["width"], stream["height"]), (320, 180))
        data = run(FFMPEG + ["-i", path, "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
        self.assertGreater(len(data), 30 * 3)
        self.assertGreater(data[1], 160)
        self.assertGreater(data[-1], 160)
        self.assertLess(max(data[0::3]), 85)
        self.studio.handle(
            dict(
                nativeCommand="startRecording",
                screen="desktop",
                camera=False,
                mic=False,
                systemAudio=False,
                fps=30,
                includesRecorderUI=True,
                screenBitrate=7_200_000,
                region=dict(x=0, y=0, width=320, height=180, sourceWidth=640, sourceHeight=480),
            )
        )
        self.wait_for_media(0.5)
        path = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"]) / "screen.mp4"
        included = run(FFMPEG + ["-i", path, "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
        self.assertGreater(min(included[0::3]), 165)
        self.assertLess(max(included[1::3]), 85)

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_region_limits_the_raw_video_and_rejects_stale_coordinates(self):
        region = dict(x=40, y=32, width=320, height=180, sourceWidth=640, sourceHeight=480)
        request = dict(
            nativeCommand="startRecording",
            screen="desktop",
            region=region,
            mic=False,
            camera=False,
            systemAudio=False,
            fps=24,
        )
        with self.assertRaises(ValueError):
            self.studio.handle(dict(request, region=dict(region, sourceHeight=520)))
        with self.assertRaises(ValueError):
            self.studio.handle(dict(request, region=dict(region, width=640)))
        self.studio.handle(request)
        self.wait_for_media(0.7)
        path = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"])
        info = probe(path / "screen.mp4")["streams"][0]
        self.assertEqual((info["width"], info["height"]), (320, 180))
        points = json.loads((path / "cursor-track.json").read_text())["samples"]
        self.assertTrue(points)
        self.assertTrue(all(0 <= point["x"] <= 1 and 0 <= point["y"] <= 1 for point in points if point["visible"]))

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_watch_capture_without_sampling_the_screen_for_notes(self):
        scene = self.studio.engine(command="applyPreset", preset="Screen Fullscreen", layout="YouTube 16:9")
        scene.update(canvasWidth=320, canvasHeight=180)
        request = dict(
            scene=scene,
            screen="desktop",
            camera=False,
            mic=False,
            systemAudio=False,
            fps=24,
            monitorRecording=True,
            readsScreen=False,
            display=dict(width=640, height=480),
        )
        self.studio.handle(dict(nativeCommand="startRecording", **request))
        for index in range(2):
            self.frame.clear()
            self.studio.handle(dict(nativeCommand="monitorRecording", enabled=True, scene=scene, extras={}))
            self.assertTrue(self.frame.wait(10))
            self.assertEqual(self.studio.handle(dict(nativeCommand="liveScreen")), {})
            if index == 0:
                self.studio.handle(dict(nativeCommand="pauseRecording"))
                self.assertIsNone(self.studio.stream)
                self.studio.handle(dict(nativeCommand="pauseRecording"))
        directory = Path(self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"])
        self.assertIsNone(self.studio.stream)
        self.assertFalse(list(directory.glob("**/*.jpg")))
        self.assertGreater(float(probe(directory / "screen.mp4")["format"]["duration"]), 0.3)

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires a private Xvfb display")
    def test_preview_pause_and_restore_scene(self):
        scene = self.studio.engine(command="applyPreset", preset="Screen Fullscreen", layout="Shorts 9:16")
        scene.update(canvasWidth=180, canvasHeight=320, canvasPadding=0.08, backgroundStyle="midnight")
        request = dict(
            scene=scene, screen="desktop", camera=False, mic=False, systemAudio=False, fps=24, readsScreen=True
        )
        self.studio.handle(dict(nativeCommand="startPreview", **request))
        self.assertTrue(self.frame.wait(8))
        self.studio.handle(dict(nativeCommand="startRecording", **request))
        self.wait_for_media(1.15)
        image = self.studio.handle(dict(nativeCommand="liveScreen"))
        self.assertTrue(base64.b64decode(image["jpeg"]).startswith(bytes([255, 216, 255])))
        private = Path(self.studio.capture.part.live_folder.name)
        self.assertTrue(self.studio.handle(dict(nativeCommand="pauseRecording"))["paused"])
        self.assertIsNone(self.studio.capture.part)
        self.assertFalse(private.exists())
        self.assertEqual(self.studio.handle(dict(nativeCommand="liveScreen")), {})
        self.assertFalse(self.studio.handle(dict(nativeCommand="pauseRecording"))["paused"])
        self.wait_for_media(self.studio.capture.completed + 0.8)
        directory = self.studio.handle(dict(nativeCommand="stopRecording"))["takeDir"]
        opened = self.studio.handle(dict(command="openTake", directory=directory))
        cursor = json.loads((Path(directory) / "cursor-track.json").read_text())
        self.assertEqual({p["segment"] for p in cursor["samples"]}, {0, 1})
        self.assertEqual(
            {file.name for file in Path(directory).glob(".blitzrecorder-*")}, {".blitzrecorder-edit.lock"}
        )
        self.assertEqual(opened["take"]["scene"]["canvasPadding"], 0.08)
        self.assertEqual(opened["take"]["cuts"], [])
        self.assertEqual(opened["take"]["scene"]["canvasWidth"], 180)
        preview = self.studio.handle(dict(nativeCommand="openTakePlayback", directory=directory, scene=scene))
        self.assertGreater(preview["durationSec"], 1.4)
        self.assertEqual(preview["inputs"]["screen"]["fps"], 24)
        result = self.studio.handle(dict(nativeCommand="exportTake", directory=directory, scene=scene))
        video = probe(Path(result["outputPath"]))["streams"][0]
        self.assertEqual((video["width"], video["height"]), (180, 320))

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires GStreamer")
    def test_portal_snapshot_is_private_and_never_used_for_recording(self):
        from portal import ScreenCast

        class SharedScreen(ScreenCast):
            def __init__(self):
                self.size = (320, 240)
                self.window = False
                self.subscriptions = []
                self.session = None
                self.opened = 0

            def stream(self, fps):
                self.opened += 1
                return subprocess.Popen(
                    [
                        "gst-launch-1.0",
                        "-e",
                        "-q",
                        "videotestsrc",
                        "is-live=true",
                        "pattern=blue" if self.opened == 1 else "pattern=green",
                        "!",
                        f"video/x-raw,format=I420,framerate={fps}/1",
                        "!",
                        "y4menc",
                        "!",
                        "fdsink",
                        "fd=1",
                    ],
                    stdout=subprocess.PIPE,
                )

        portal = SharedScreen()
        studio = self.studio
        studio.portal = portal
        events = []

        def hide():
            events.append("hide")
            return lambda: events.append("show")

        studio.hide_for_snapshot = hide
        studio.hide_for_recording = hide
        scene = studio.engine(command="applyPreset", preset="Screen Fullscreen", layout="YouTube 16:9")
        scene.update(canvasWidth=320, canvasHeight=180)
        request = dict(scene=scene, screen="portal", camera="", mic=False, systemAudio=False, fps=24)
        for _ in range(2):
            self.frame.clear()
            studio.handle(dict(nativeCommand="startPreview", **request))
            self.assertTrue(self.frame.wait(8))
            self.assertEqual(portal.opened, 1)
            self.assertTrue(studio.screen_photo.exists())
            self.assertEqual(events, ["hide", "show"])
        with patch("studio.x11", return_value=False):
            studio.handle(dict(nativeCommand="portalScreen", refresh=True))
        self.assertFalse(studio.screen_photo.exists())
        studio.handle(dict(nativeCommand="startRecording", **request))
        self.wait_for_media(0.55)
        self.assertEqual(events[-1], "hide")
        studio.handle(dict(nativeCommand="pauseRecording"))
        self.assertEqual(events[-1], "show")
        studio.handle(dict(nativeCommand="pauseRecording"))
        self.assertEqual(events[-1], "hide")
        self.wait_for_media(studio.capture.completed + 0.45)
        directory = Path(studio.handle(dict(nativeCommand="stopRecording"))["takeDir"])
        self.assertEqual(events, ["hide", "show"] * 3)
        self.assertFalse(studio.screen_photo.exists())
        data = subprocess.check_output(
            FFMPEG
            + ["-i", directory / "screen.mp4", "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
        )
        self.assertGreater(len(data), 3 * 14)
        self.assertTrue(all(green > 180 for green in data[1::3]))
        self.assertTrue(all(blue < 60 for blue in data[2::3]))
        portal.window = True
        studio.portal = portal
        previous = portal.opened
        self.frame.clear()
        studio.handle(dict(nativeCommand="startPreview", **request))
        self.assertTrue(self.frame.wait(8))
        self.assertEqual(portal.opened, previous + 1)
        self.assertFalse(studio.screen_photo.exists())
        self.assertEqual(events, ["hide", "show"] * 3)

    @unittest.skipUnless(os.environ.get("BR_XVFB_TEST"), "requires GStreamer")
    def test_portal_media_pipe(self):
        class TestPipe:
            size = (320, 240)

            def stream(self, fps):
                return subprocess.Popen(
                    [
                        "gst-launch-1.0",
                        "-e",
                        "-q",
                        "videotestsrc",
                        "is-live=true",
                        "!",
                        "videoconvert",
                        "!",
                        f"video/x-raw,format=I420,framerate={fps}/1",
                        "!",
                        "y4menc",
                        "!",
                        "fdsink",
                        "fd=1",
                    ],
                    stdout=subprocess.PIPE,
                )

        capture = Capture(
            root=self.root,
            request=dict(
                screen="portal",
                fps=30,
                region=dict(x=16, y=20, width=160, height=96, sourceWidth=320, sourceHeight=240),
            ),
            portal=TestPipe(),
            send=self.receive,
        )
        self.wait_for_media(0.6)
        capture.finish()
        info = probe(capture.directory / "screen.mp4")
        self.assertGreater(float(info["format"]["duration"]), 0.4)
        self.assertEqual((info["streams"][0]["width"], info["streams"][0]["height"]), (160, 96))

    def test_import_edits_and_versions(self):
        movie = self.root / "A demo.mp4"
        run(
            FFMPEG
            + [
                "-f",
                "lavfi",
                "-i",
                "color=c=blue:s=320x180:r=30:d=2",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440:duration=2",
                movie,
            ]
        )
        directory = import_video(source=movie, root=self.root)["takeDir"]
        path = Path(directory)
        manifest = (path / "take.json").read_bytes()
        run(FFMPEG + ["-f", "lavfi", "-i", "color=c=red:s=320x180:r=30:d=2", path / "camera.mp4"])
        scene = self.studio.engine(command="applyPreset", preset="Screen Fullscreen")
        scene.update(canvasWidth=320, canvasHeight=180, canvasPadding=0, backgroundStyle="midnight")
        next_scene = self.studio.engine(command="applyPreset", preset="Webcam Fullscreen")
        keys = ["cameraEnabled", "screenEnabled", "cameraFrame", "screenFrame", "layerOrder"]
        extras = dict(
            microphoneVolume=0,
            masks=[dict(x=0, y=0, width=0.2, height=0.2)],
            segments=[dict(time=1, layout={key: next_scene[key] for key in keys})],
        )
        captions = self.studio.handle(dict(command="openTake", directory=directory))["captions"]
        state = dict(directory=directory, scene=scene, cuts=[], extras=extras, captions=captions)
        self.studio.handle(dict(nativeCommand="openTakePlayback", **state))
        self.studio.handle(dict(nativeCommand="saveEdit", **state))
        self.studio.handle(dict(nativeCommand="closePlayback"))
        self.assertEqual(self.studio.handle(dict(nativeCommand="metadata", directory=directory))["extras"], extras)
        self.studio.handle(dict(nativeCommand="openTakePlayback", **state))
        self.studio.handle(dict(nativeCommand="seekTake", timeSec=1.2))
        first = self.studio.handle(dict(nativeCommand="exportTake", **state))
        original = Path(first["outputPath"]).read_bytes()
        self.assertEqual(len(probe(Path(first["outputPath"]))["streams"]), 1)
        for t, channel in [(0.4, 2), (1.3, 0)]:
            pixels = run(
                FFMPEG
                + [
                    "-ss",
                    str(t),
                    "-i",
                    first["outputPath"],
                    "-frames:v",
                    "1",
                    "-f",
                    "rawvideo",
                    "-pix_fmt",
                    "rgb24",
                    "-",
                ]
            )
            self.assertLess(max(pixels[3 * 330 : 3 * 330 + 3]), 25)
            self.assertGreater(pixels[(320 * 90 + 160) * 3 + channel], 210)
        extras["microphoneVolume"] = 1
        second = self.studio.handle(dict(nativeCommand="exportTake", **state))
        self.assertNotEqual(first["outputPath"], second["outputPath"])
        self.assertEqual(Path(first["outputPath"]).read_bytes(), original)
        self.assertEqual(len(probe(Path(second["outputPath"]))["streams"]), 2)
        self.assertEqual((path / "take.json").read_bytes(), manifest)
        self.assertEqual(json.loads((path / "project.blitzrecorder.json").read_text())["title"], "A demo")

    def test_cursor_and_smart_camera(self):
        path = self.root / "motion"
        path.mkdir()
        for filename, color in (("screen", "black"), ("camera", "red")):
            run(FFMPEG + ["-f", "lavfi", "-i", f"color=c={color}:s=640x360:r=24:d=2", path / f"{filename}.mp4"])
        samples = [dict(time=0, x=0.25, y=0.25, clicked=True, rendered=True)]
        (path / "cursor-track.json").write_text(json.dumps(dict(version=2, samples=samples)))
        scene = self.studio.engine(command="applyPreset", preset="Camera Inset", layout="YouTube 16:9")
        scene.update(
            canvasWidth=640,
            canvasHeight=360,
            canvasPadding=0,
            backgroundStyle="black",
            cameraFrame=dict(x=0.7, y=0.7, width=0.25, height=0.25),
        )
        state = dict(
            directory=str(path),
            scene=scene,
            extras=dict(smartCamera=True, cursor=dict(ink="mint", cursorScale=2.5)),
            zoomEvents=[
                dict(
                    startTime=0.5,
                    peakStart=0.8,
                    peakEnd=1.5,
                    endTime=1.9,
                    centerX=0.95,
                    centerY=0.9,
                    targetScale=1.7,
                )
            ],
        )
        opened = self.studio.handle(dict(nativeCommand="openTakePlayback", **state))
        self.assertTrue(opened["hasPointer"] and opened["hasClicks"])
        self.assertTrue(self.frame.wait(8))
        output = self.studio.handle(dict(nativeCommand="exportTake", **state))["outputPath"]

        def pixels(t):
            return run(
                FFMPEG
                + ["-ss", str(t), "-i", output, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"]
            )

        before = pixels(0.1)
        during = pixels(1.1)
        after = pixels(1.95)
        pointer = [(y * 640 + x) * 3 + 1 for y in range(90, 112) for x in range(160, 178)]
        self.assertGreater(max(before[i] for i in pointer), 150)
        for frame, expected in ((before, True), (during, False), (after, True)):
            self.assertEqual(frame[(640 * 297 + 530) * 3] > 170, expected)
            self.assertEqual(frame[(640 * 297 + 110) * 3] > 170, not expected)

    def test_edit_and_export(self):
        path = self.root / "take-é"
        path.mkdir()
        run(
            FFMPEG
            + [
                "-f",
                "lavfi",
                "-i",
                "color=c=blue:s=320x180:r=30:d=3",
                "-f",
                "lavfi",
                "-i",
                "color=c=red:s=160x90:r=30:d=3",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=440:duration=3",
                "-map",
                "0:v",
                path / "screen.mp4",
                "-map",
                "1:v",
                path / "camera.mp4",
                "-map",
                "2:a",
                path / "audio.m4a",
            ]
        )
        scene = self.studio.engine(command="applyPreset", preset="Camera Inset")
        cuts = [dict(id=str(uuid.uuid4()), start=0.5, end=1.5, kind="manual", source="user", isEnabled=True)]
        self.studio.engine(command="saveProject", directory=str(path), scene=scene, cuts=cuts)
        style = dict(
            directory=str(path),
            canvasWidth=320,
            canvasHeight=180,
            exportFps=24,
            screenX=0,
            screenY=0,
            screenW=1,
            screenH=1,
            cameraX=0.5,
            cameraY=0.5,
            cameraW=0.5,
            cameraH=0.5,
            cameraCornerRadius=24,
            shadowEnabled=True,
        )
        result = self.studio.handle(dict(nativeCommand="openTakePlayback", **style))
        self.assertTrue(result["hasCamera"])
        self.assertTrue(result["hasAudio"])
        values = self.studio.handle(dict(nativeCommand="audioLevels", directory=str(path)))["rmsDb"]
        self.assertGreater(max(values), -60)
        self.assertTrue(self.frame.wait(5))
        self.frame.clear()
        self.studio.handle(dict(nativeCommand="seekTake", timeSec=2))
        self.assertTrue(self.frame.wait(5))
        self.assertAlmostEqual(self.studio.timeline["editedDuration"], 2, places=1)
        events = [
            dict(
                startTime=i / 100,
                peakStart=(i + 0.2) / 100,
                peakEnd=(i + 0.6) / 100,
                endTime=(i + 0.9) / 100,
                targetScale=1.65,
                centerX=0.65,
                centerY=0.6,
            )
            for i in range(201)
        ]
        self.studio.handle(dict(nativeCommand="exportTake", zoomEvents=events, **style))
        output = path / "export.mp4"
        info = probe(output)
        self.assertEqual([x["codec_name"] for x in info["streams"]], ["h264", "aac"])
        self.assertEqual(info["streams"][0]["r_frame_rate"], "24/1")
        self.assertAlmostEqual(float(info["format"]["duration"]), 2, delta=0.08)
        image = run(FFMPEG + ["-i", output, "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
        self.assertGreater(image[2], 220)
        self.assertGreater(image[(320 * 135 + 240) * 3], 220)
        self.assertLess(image[(320 * 91 + 161) * 3], 80)
        self.assertRaises(
            ValueError, self.studio.handle, dict(command="openTake", directory=str(path.parent.parent))
        )


if __name__ == "__main__":
    unittest.main()
