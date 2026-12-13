import array
import base64
import subprocess
import tempfile
import unittest
from pathlib import Path

from library import import_music, thumbnail
from media import FFMPEG, export, levels, music_gain, probe, render_args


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

    def test_export_speed_and_encoding_profiles(self):
        track = self.root / "source.wav"
        subprocess.run(
            FFMPEG
            + ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1", "-ac", "2", str(track)],
            check=True,
        )
        take = dict(directory=self.root, screenPath=str(self.video), microphonePath=str(track))
        for codec, extension, rate in [("prores", "mov", 320000), ("hevc", "m4v", 96000), ("h264", "mp4", 192000)]:
            self.style.update(outputFormat=extension, videoCodec=codec, audioBitrate=rate, exportSpeed=1.5)
            movie = export(take=take, style=self.style, timeline=self.timeline)
            path = Path(movie["outputPath"])
            info = probe(path)
            video = next(track for track in info["streams"] if track["codec_type"] == "video")
            self.assertEqual(video["codec_name"], codec)
            self.assertEqual(int(video["nb_frames"]), 16)
            self.assertAlmostEqual(movie["duration"], 2 / 3, delta=0.035)
            if codec == "prores":
                self.assertEqual(video["codec_tag_string"], "apcn")
                self.assertEqual(video["pix_fmt"], "yuv422p10le")
            if codec == "hevc":
                self.assertEqual(video["codec_tag_string"], "hvc1")
            data = subprocess.check_output(
                FFMPEG + ["-i", path, "-map", "0:a:0", "-ac", "1", "-ar", "48000", "-f", "s16le", "-"]
            )
            samples = memoryview(data).cast("h")
            self.assertAlmostEqual(len(samples), 32000, delta=1024)
            middle = samples[4000:28000]
            self.assertAlmostEqual(sum(a < 0 <= b for a, b in zip(middle, middle[1:])), 220, delta=3)
        for overrides in [
            dict(exportSpeed=2.1),
            dict(videoCodec="other"),
            dict(videoCodec="prores", outputFormat="mp4"),
        ]:
            with self.assertRaises(ValueError):
                render_args(take=take, style=dict(self.style, **overrides), timeline=self.timeline)

    def test_containers_quality_and_versioning(self):
        track = self.root / "source.wav"
        subprocess.run(
            FFMPEG
            + [
                "-f",
                "lavfi",
                "-i",
                "anoisesrc=seed=110:sample_rate=48000:duration=1[a];"
                "anoisesrc=seed=352:sample_rate=48000:duration=1[b];[a][b]join=inputs=2:channel_layout=stereo",
                "-ac",
                "2",
                str(track),
            ],
            check=True,
        )
        take = dict(directory=self.root, screenPath=str(self.video), microphonePath=str(track))
        for extension, rate, brand in [("mov", 256000, "qt"), ("m4v", 320000, "M4V"), ("mp4", 192000, "isom")]:
            self.style.update(outputFormat=extension, audioBitrate=rate)
            first = self.root / f"export.{extension}"
            first.write_bytes(b"keep")
            result = export(take=take, style=self.style, timeline=self.timeline)
            path = Path(result["outputPath"])
            self.assertEqual(path.name, f"export-2.{extension}")
            self.assertEqual(first.read_bytes(), b"keep")
            data = probe(path)
            self.assertEqual(data["format"]["tags"]["major_brand"].strip(), brand)
            streams = {stream["codec_type"]: stream for stream in data["streams"]}
            self.assertEqual(streams["video"]["codec_name"], "h264")
            self.assertEqual(streams["audio"]["codec_name"], "aac")
            self.assertAlmostEqual(int(streams["audio"]["bit_rate"]), rate, delta=rate * 0.15)
        self.style["outputFormat"] = "../mov"
        with self.assertRaises(ValueError):
            export(take=take, style=self.style, timeline=self.timeline)

    def test_music_under_speech_has_attack_and_release_on_exact_samples(self):
        filters = music_gain(
            dict(musicVolume=0.5, musicDucking=[dict(start=0.125, end=0.625), dict(start=0.90, end=0.94)])
        )
        raw = subprocess.check_output(
            FFMPEG + ["-f", "lavfi", "-i", "aevalsrc=0.5|0.25:s=48000:d=1", "-af", filters, "-f", "s16le", "-"]
        )
        samples = array.array("h", raw)
        self.assertEqual(len(samples), 96000)
        for seconds, gain in [
            (0, 1),
            (0.125, 1),
            (0.165, 0.625),
            (0.205, 0.25),
            (0.375, 0.25),
            (0.5, 0.625),
            (0.625, 1),
            (0.92, 0.625),
            (0.96, 1),
        ]:
            i = round(seconds * 48000) * 2
            self.assertAlmostEqual(samples[i], round(gain * 8192), delta=1)
            self.assertAlmostEqual(samples[i + 1], round(gain * 4096), delta=1)

    def test_waveform_levels_and_long_timeline_thumbnails(self):
        track = self.root / "chapters.mp4"
        subprocess.run(
            FFMPEG
            + [
                "-f",
                "lavfi",
                "-i",
                "color=red:s=128x72:d=22:r=2,drawbox=c=blue:enable='gte(t,11)':t=fill",
                "-f",
                "lavfi",
                "-i",
                "sine=frequency=330:sample_rate=48000:duration=22",
                "-af",
                "volume=enable='gte(t,11)':volume=0",
                "-c:a",
                "aac",
                "-c:v",
                "libx264",
                str(track),
            ],
            check=True,
        )
        rms = levels(track)
        self.assertLessEqual(abs(len(rms) - 440), 1)
        self.assertGreater(rms[0], -40)
        self.assertEqual(rms[-1], -90)
        result = thumbnail(track, filmstrip=True)
        self.assertTrue(result["filmstrip"])
        jpg = base64.b64decode(result["image"].split(",")[1])
        pixels = subprocess.check_output(
            FFMPEG + ["-i", "-", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], input=jpg
        )
        self.assertEqual(len(pixels), 14 * 96 * 54 * 3)
        self.assertGreater(pixels[0], 200)
        self.assertGreater(pixels[-1], 200)
        self.assertLess(pixels[-3], 30)

    def pixels(self, take=None):
        args = render_args(
            take=take or {"screenPath": str(self.video), "directory": str(self.root)},
            style=self.style,
            timeline=self.timeline,
        )
        path = self.root / "edit.mp4"
        subprocess.run([*args, "-y", str(path)], check=True)
        data = subprocess.check_output(FFMPEG + ["-i", str(path), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
        self.assertEqual(len(data), 24 * 128 * 72 * 3)

        def at(*, frame, x, y=36):
            index = ((frame * 72 + y) * 128 + x) * 3
            return list(data[index : index + 3])

        return at

    def test_scene_transition_moves_frames_crops_and_backdrops(self):
        before = dict(
            self.style,
            screenW=0.5,
            screenH=0.5,
            screenUV=dict(x=0, y=0, width=0.5, height=1),
            screenCornerRadius=3,
            screenShadowEnabled=True,
            backgroundStyle=0,
            layerOrder=["screen"],
        )
        after = dict(
            before,
            screenX=0.5,
            screenY=0.5,
            screenW=0.25,
            screenH=0.25,
            screenUV=dict(x=0.5, y=0, width=0.5, height=1),
            backgroundStyle=-256,
        )
        effect = {"duration": 0.5, "curve": "easeInOut", "from": before, "to": after}
        self.style["segments"] = [dict(time=0, style=before), dict(time=0.25, style=after, transition=effect)]
        at = self.pixels()
        self.assertGreater(min(at(frame=6, x=8, y=8)), 220)
        self.assertLess(max(at(frame=6, x=115, y=60)), 20)
        self.assertLess(at(frame=12, x=5, y=9)[0], 20)
        self.assertAlmostEqual(at(frame=12, x=115, y=60)[2], 128, delta=22)
        self.assertGreater(min(at(frame=12, x=40, y=30)), 215)
        self.assertGreater(at(frame=12, x=70, y=30)[0], 215)
        self.assertLess(at(frame=12, x=70, y=30)[1], 35)
        self.assertGreater(at(frame=18, x=74, y=45)[0], 215)
        self.assertGreater(at(frame=18, x=115, y=60)[2], 220)

    def test_scene_transition_obeys_curve_fade_and_seek(self):
        before = dict(
            self.style,
            screenOpacity=1,
            screenCornerRadius=3,
            screenShadowEnabled=True,
            backgroundStyle=0,
            layerOrder=["screen"],
        )
        after = dict(before, screenOpacity=0)
        effect = {"duration": 0.5, "curve": "quick", "from": before, "to": after}
        pause = dict(after, layerOrder=[], pauseMessage="Pause")
        self.style["segments"] = [dict(time=0, style=before), dict(time=0.25, style=pause, transition=effect)]
        at = self.pixels()
        self.assertGreater(min(at(frame=6, x=20)), 230)
        self.assertAlmostEqual(at(frame=12, x=20)[0], 80, delta=12)
        self.assertLess(max(at(frame=18, x=20)), 20)
        args = render_args(
            take={"screenPath": str(self.video)},
            style=self.style,
            timeline=self.timeline,
            preview=True,
            still=True,
            start=0.5,
        )
        jpeg = subprocess.check_output(args)
        pixels = subprocess.check_output(
            FFMPEG + ["-i", "-", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], input=jpeg
        )
        self.assertAlmostEqual(pixels[(36 * 128 + 20) * 3], 80, delta=16)

    def test_camera_person_can_fill_a_cutout_or_rise_above_the_panel(self):
        image = Path(__file__).parent / "ui/looks/original.jpg"
        camera = self.root / "camera.mp4"
        subprocess.run(
            FFMPEG
            + [
                "-loop",
                "1",
                "-framerate",
                "24",
                "-i",
                str(image),
                "-t",
                "1",
                "-c:v",
                "libx264",
                "-pix_fmt",
                "yuv420p",
                str(camera),
            ],
            check=True,
        )
        style = dict(
            cameraEnabled=True,
            cameraX=0,
            cameraY=0,
            cameraW=1,
            cameraH=1,
            cameraUV=dict(x=0, y=0, width=1, height=1),
            screenEnabled=False,
            layerOrder=["camera"],
            cameraShadowEnabled=True,
            cameraCornerRadius=6,
            backgroundStyle=0,
        )
        self.style["segments"] = [
            dict(time=0, style=style),
            dict(time=0.25, style=dict(style, cameraHeadroom=0.35)),
            dict(time=0.5, style=dict(style, cameraHeadroom=1)),
            dict(time=0.75, style=dict(style, cameraHeadroom=1, cameraOpacity=0.5)),
        ]
        at = self.pixels(dict(cameraPath=str(camera), directory=str(self.root)))
        self.assertGreater(at(frame=2, x=10, y=9)[0], 80)
        for frame in (8, 15, 20):
            self.assertLess(max(at(frame=frame, x=10, y=9)), 38)
            self.assertGreater(at(frame=frame, x=77, y=18)[0], 44)
        self.assertGreater(at(frame=8, x=10, y=46)[0], 80)
        self.assertLess(max(at(frame=15, x=10, y=46)), 38)
        self.assertAlmostEqual(at(frame=20, x=77, y=18)[0] * 2, at(frame=15, x=77, y=18)[0], delta=24)

    def test_angle_cut_swaps_tracks_without_losing_the_second_camera(self):
        from library import add_camera_angles, describe

        take = dict(cameraPath=str(self.video), directory=str(self.root))
        second = self.root / "camera-2.mp4"
        subprocess.run(
            FFMPEG + ["-f", "lavfi", "-i", "color=blue:s=96x96:d=1:r=24", "-c:v", "libx264", second], check=True
        )
        (self.root / "camera-0.mp4").touch()
        (self.root / "camera-3.mov").symlink_to(second)
        add_camera_angles(take)
        info = describe(take)
        self.assertEqual(set(info), {"camera", "camera-2"})
        self.assertEqual(info["camera-2"]["width"], 96)
        camera = dict(
            cameraEnabled=True,
            cameraX=0,
            cameraY=0,
            cameraW=1,
            cameraH=1,
            layerOrder=["camera"],
            cameraAngle=1,
            screenEnabled=False,
        )
        pair = dict(
            camera,
            cameraW=0.5,
            secondCameraEnabled=True,
            secondCameraX=0.5,
            secondCameraY=0,
            secondCameraW=0.5,
            secondCameraH=1,
            secondCameraAngle=2,
            layerOrder=["camera", "secondCamera"],
        )
        self.style["segments"] = [
            dict(time=0, style=camera),
            dict(time=0.25, style=dict(camera, cameraAngle=2)),
            dict(time=0.5, style=pair),
            dict(time=0.75, style=dict(pair, cameraAngle=2, secondCameraAngle=1)),
        ]
        at = self.pixels(take)
        self.assertGreater(at(frame=2, x=100)[0], 220)
        self.assertGreater(at(frame=9, x=100)[2], 220)
        for frame, red, blue in [(15, 54, 94), (21, 114, 42)]:
            self.assertGreater(at(frame=frame, x=red)[0], 220)
            self.assertGreater(at(frame=frame, x=blue)[2], 220)
            self.assertLess(at(frame=frame, x=blue)[0], 30)
        self.style["masks"] = [dict(source="camera", x=0, y=0, width=0.15, height=0.15, style="cover")]
        args = render_args(
            take=take, style=self.style, timeline=self.timeline, preview=True, start=0.81, still=True
        )
        jpeg = subprocess.check_output(args)
        pixels = subprocess.check_output(
            FFMPEG + ["-i", "-", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"], input=jpeg
        )
        left = (128 * 36 + 30) * 3
        right = (128 * 36 + 105) * 3
        self.assertGreater(pixels[left + 2], 205)
        self.assertGreater(pixels[right], 205)
        self.assertLess(pixels[left], 40)
        del take["camera-2Path"]
        with self.assertRaisesRegex(ValueError, "Camera 2 is missing"):
            self.pixels(take)

    def test_keyframe_zoom_holds_and_applies_the_destination_easing(self):
        self.style["zoomKeyframes"] = [
            dict(time=0, amount=0.5, position=dict(x=-1, y=0), easing="easeInOut"),
            dict(time=0.5, amount=0.5, position=dict(x=1, y=0), easing="linear"),
            dict(time=1, amount=0.5, position=dict(x=-1, y=0), easing="easeInOut"),
        ]
        at = self.pixels()
        self.assertGreater(at(frame=0, x=118)[1], 210)
        self.assertGreater(at(frame=3, x=88)[1], 210)
        self.assertLess(at(frame=3, x=103)[1], 30)
        self.assertLess(at(frame=12, x=8)[1], 30)
        self.assertLess(at(frame=15, x=27)[1], 30)
        self.assertGreater(at(frame=15, x=12)[1], 210)
        self.assertGreater(at(frame=23, x=110)[1], 210)

    def test_caption_timing_with_gaps_and_adjacent_cues(self):
        folder = self.root / ".captions-3352746F-8243-4AB3-8527-4F6315FF421C"
        folder.mkdir()
        for index, color in enumerate(["black@0", "black", "blue", "black"]):
            subprocess.run(
                [
                    *FFMPEG,
                    "-f",
                    "lavfi",
                    "-i",
                    f"color={color}:size=24x16,format=rgba",
                    "-frames:v",
                    "1",
                    "-threads",
                    "1",
                    str(folder / f"{index}.png"),
                ],
                check=True,
            )
        self.style["captionLayer"] = dict(
            folder=folder.name,
            x=12,
            y=24,
            spans=[dict(start=0.125, end=0.25), dict(start=0.25, end=0.5), dict(start=0.75, end=0.875)],
        )
        at = self.pixels()
        for frame in range(24):
            color = at(frame=frame, x=20, y=33)
            if frame in [3, 4, 5, 18, 19, 20]:
                self.assertLess(max(color), 40, frame)
            elif 6 <= frame < 12:
                self.assertGreater(color[2] - color[0], 160, frame)
            else:
                self.assertGreater(min(color), 205, frame)

    def test_music_loops_over_cuts_fades_and_seeks_in_edited_time(self):
        track = self.root / "Étude 1.wav"
        subprocess.run(FFMPEG + ["-f", "lavfi", "-i", "sine=frequency=493:duration=0.16", track], check=True)
        music = import_music(directory=self.root, source=track)
        self.assertEqual(music["title"], "Étude 1")
        song = self.root / music["file"]
        self.style.update(musicPath=song, musicFrames=(song.stat().st_size - 44) // 4, musicVolume=0.8)
        self.timeline.update(editedDuration=0.8, removedRanges=[dict(start=0.2, end=0.4)])
        params = dict(take={"screenPath": str(self.video)}, style=self.style, timeline=self.timeline)
        output = self.root / "music.mp4"
        subprocess.run([*render_args(**params), "-y", output], check=True)
        samples = array.array(
            "h", subprocess.check_output(FFMPEG + ["-i", output, "-ac", "1", "-ar", "48000", "-f", "s16le", "-"])
        )
        self.assertTrue(38000 <= len(samples) <= 40000)
        self.assertGreater(max(map(abs, samples[17000:18000])), 800)
        self.assertLess(max(map(abs, samples[38000:38400])), 200)
        params.update(preview=True, start=0.58)
        args = render_args(**params)
        self.assertAlmostEqual(float(args[args.index("-stream_loop") + 3]), 0.06, places=4)
        self.assertNotIn(song, render_args(**params, monitor=0))
        self.assertNotIn(song, render_args(**params, still=True))

    def test_gentle_motion_follows_the_edited_clock_and_wraps_after_eight_seconds(self):
        def frames(start=0):
            args = render_args(
                take={"screenPath": str(self.video), "directory": str(self.root)},
                style=self.style,
                timeline=self.timeline,
                start=start,
            )
            raw = subprocess.check_output(
                [*args[: args.index("-c:v")], "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
            )
            return [raw[i : i + 128 * 72 * 3] for i in range(0, len(raw), 128 * 72 * 3)]

        self.style.update(backgroundStyle=140, screenEnabled=False, pauseMessage="Pause")
        self.timeline.update(takeDuration=8.5, editedDuration=8.5)
        reference = frames()
        self.assertEqual(len(reference), 204)
        self.assertEqual(reference[0], reference[1])
        self.assertNotEqual(reference[0], reference[2])
        self.assertNotEqual(reference[0], reference[96])
        self.assertEqual(reference[0], reference[192])
        self.timeline.update(removedRanges=[dict(start=0.25, end=0.75)], editedDuration=8.0)
        edited = frames()
        self.assertEqual(len(edited), 192)
        self.assertEqual(edited, reference[:192])
        self.assertEqual(frames(1.0), reference[12:192])
        self.assertEqual(frames(8.0), reference[180:192])

    def test_project_photo_and_blur_follow_each_aspect_ratio(self):
        image = self.root / "Backgrounds/2E4ABBE5-77E1-4A4D-89D4-0D0B4FF94479.jpg"
        image.parent.mkdir()
        filters = "color=black:s=256x256:d=1:r=1,drawbox=x=128:y=0:w=128:h=256:c=white:t=fill"
        subprocess.run(FFMPEG + ["-f", "lavfi", "-i", filters, "-frames:v", "1", str(image)], check=True)
        for width, height in ((128, 72), (72, 128), (128, 128)):
            canvas = dict(
                self.style,
                canvasWidth=width,
                canvasHeight=height,
                screenY=0.4,
                screenH=0.2,
                backgroundImage=str(image),
            )
            style = dict(
                canvas,
                segments=[dict(time=0, style=canvas), dict(time=0.5, style=dict(canvas, backgroundBlur=0.035))],
            )
            args = render_args(
                take={"screenPath": str(self.video), "directory": str(self.root)},
                style=style,
                timeline=self.timeline,
            )
            path = self.root / "photo.mp4"
            subprocess.run([*args, "-y", str(path)], check=True)
            data = subprocess.check_output(FFMPEG + ["-i", str(path), "-pix_fmt", "gray", "-f", "rawvideo", "-"])
            self.assertEqual(len(data), width * height * 24)
            first = (height // 6) * width + width // 2
            blurred = first + 18 * width * height
            self.assertLess(data[first - 2], 30)
            self.assertGreater(data[first + 1], 220)
            self.assertTrue(40 < data[blurred - 2] < 135)
            self.assertTrue(120 < data[blurred + 1] < 220)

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

    def test_range_volume_uses_original_samples_across_cuts_and_seeks(self):
        track = self.root / "stereo.wav"
        subprocess.run(FFMPEG + ["-f", "lavfi", "-i", "aevalsrc=0.25|-0.25:s=48000:d=1", str(track)], check=True)
        self.style["audioRegions"] = [
            dict(source="System Audio", start=0, end=1, volume=0),
            dict(source="Microphone", start=0.125, end=0.625, volume=0),
            dict(source="Microphone", start=0.625, end=0.755, volume=0.25),
        ]
        self.timeline.update(removedRanges=[dict(start=0.2, end=0.5)], editedDuration=0.7)

        def samples(start):
            args = render_args(
                take=dict(screenPath=str(self.video), microphonePath=str(track)),
                style=self.style,
                timeline=self.timeline,
                start=start,
            )
            test = args[: args.index("[video]") + 1] + [
                "-f",
                "null",
                "-",
                "-map",
                "[audio]",
                "-ac",
                "2",
                "-f",
                "s16le",
                "pipe:1",
            ]
            return memoryview(subprocess.check_output(test)).cast("h")

        pcm = samples(0)
        self.assertEqual(len(pcm), 2 * 33600)
        for index, value in [(5999, 8192), (6000, 0), (15599, 0), (15600, 2048), (21839, 2048), (21840, 8192)]:
            self.assertEqual(list(pcm[index * 2 : index * 2 + 2]), [value, -value])
        self.assertEqual(samples(0.6).tobytes(), pcm[14400 * 2 :].tobytes())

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
        fast = render_args(**args, preview=True, speed=2.5)
        self.assertIn("atempo=2,atempo=1.25", fast[fast.index("-filter_complex") + 1])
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
