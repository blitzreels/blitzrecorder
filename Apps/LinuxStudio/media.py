import base64
import datetime
import json
import os
import select
import shutil
import signal
import struct
import subprocess
import tempfile
import threading
import time
import uuid
from fractions import Fraction
from functools import cache
from pathlib import Path

import transitions
from audio_capture import AudioCapture
from recording_journal import CURSOR
from sources import (
    CursorTrack,
    camera_devices,
    camera_format,
    composite_source,
    isolated_window,
    portal_crop,
    source_args,
    window_catalog,
)

PORTRAIT = Path(__file__).resolve().parent / "Portrait"
os.environ["FREI0R_PATH"] = str(PORTRAIT)
FFMPEG = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin"]
GRADIENTS = Path(__file__).parent / "ui/gradients"
if not GRADIENTS.is_dir():
    GRADIENTS = Path(__file__).parent.parent / "Desktop/ui/gradients"


def run(args, **options):
    result = subprocess.run(args, capture_output=True, **options)
    if result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace")[-500:] or f"{args[0]} failed")
    return result.stdout


def probe(path):
    raw = run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path])
    data = json.loads(raw)
    if not data["streams"] or float(data["format"].get("duration", 0)) <= 0:
        raise ValueError(f"No usable media in {path.name}")
    return data


class Capture:
    def __init__(self, *, root, request, portal, send):
        self.portal = portal
        self.request = request
        self.request.pop("_windowCanvas", None)
        self.completed = 0
        self.journal = None
        self.send = send
        self.part = CapturePart(
            root=root, request=request, portal=portal, audio=None, on_time=self.report, on_stop=self.interrupted
        )
        self.audio = self.part.audio
        self.directory = self.part.directory
        self.parts = [self.directory]
        self.names = [path.name for path in self.part.files]

    def windows(self, *, focused):
        if not self.request.get("_windowCanvas") or not self.part:
            return []
        return window_catalog(focused=focused)

    def switch_window(self, request):
        if not self.part or not self.request.get("_windowCanvas"):
            raise ValueError("Start a window recording to change windows.")
        source = self.part.source
        candidate = next(
            (
                item
                for item in self.windows(focused=request.get("follow") is True)
                if item["id"] == request.get("screen") and item["owner"] == request.get("owner")
            ),
            None,
        )
        if not candidate:
            raise ValueError("This window is no longer available.")
        target = candidate["id"]
        try:
            source.stdin.write(struct.pack("=I", int(target.split(":")[1])))
            source.stdin.flush()
            if not select.select([source.stderr], [], [], 3)[0]:
                raise TimeoutError("The window switch timed out.")
            if source.stderr.read(1) != bytes([1]):
                raise ValueError("Restore the selected window and try again.")
        except OSError as error:
            raise RuntimeError("The window stopped sending frames.") from error
        self.part.cursor.target = target
        self.request.update(screen=target, display=candidate)
        return candidate

    def live_screen(self):
        if self.request.get("readsScreen") and self.part and self.part.live_folder:
            try:
                jpeg = (Path(self.part.live_folder.name) / "screen.jpg").read_bytes()
                if jpeg and len(jpeg) <= 4_000_000:
                    return {"jpeg": base64.b64encode(jpeg).decode("ascii"), "time": self.elapsed()}
            except FileNotFoundError:
                pass
        return {}

    def monitor_sources(self):
        if not self.part or not self.part.monitor_files:
            return {}
        sources = {}
        deadline = time.monotonic() + 1.5
        for name, path in self.part.monitor_files.items():
            while not path.is_file() and time.monotonic() < deadline:
                time.sleep(0.02)
            if not path.is_file():
                raise RuntimeError("The live preview is unavailable. Recording continues.")
            sources[name] = [
                "-re",
                "-f",
                "image2",
                "-pattern_type",
                "none",
                "-loop",
                "1",
                "-framerate",
                "15",
                "-threads",
                "1",
                "-i",
                str(path),
            ]
        return sources

    def interrupted(self):
        self.send(dict(event="captureStopped"))

    def report(self, *, seconds, peak):
        self.send(dict(event="recordingTime", seconds=self.completed + seconds, micPeak=peak))

    def elapsed(self):
        return self.completed + (self.part.elapsed if self.part else 0)

    def pause(self):
        part, self.part = self.part, None
        part.finish()
        self.completed += float(probe(part.files[0])["format"]["duration"])

    def resume(self):
        self.part = CapturePart(
            root=self.directory,
            request=self.request,
            portal=self.portal,
            audio=self.audio,
            on_time=self.report,
            on_stop=self.interrupted,
        )
        self.parts.append(self.part.directory)
        if self.journal:
            self.journal.resumed(self.part.directory)

    def finish(self):
        try:
            if self.part:
                self.pause()
        finally:
            if self.audio:
                self.audio.close()
        if self.audio and self.audio.error:
            raise RuntimeError(self.audio.error)
        if self.audio:
            with tempfile.TemporaryDirectory(dir=self.directory) as tmp:
                for file in self.audio.files:
                    output = Path(tmp) / file.name
                    run(
                        FFMPEG
                        + [
                            "-itsoffset",
                            str(-1024 / 48000),
                            "-i",
                            file,
                            "-c:a",
                            "copy",
                            "-t",
                            str(self.completed),
                            "-bsf:a",
                            f"setts=duration='min(DURATION,{round(self.completed * 48000)}-PTS)'",
                            "-movie_timescale",
                            "48000",
                            "-use_editlist",
                            "1",
                            output,
                        ]
                    )
                    probe(output)
                    output.replace(file)
        if len(self.parts) == 1:
            return
        names = self.names
        offset = 0
        samples = []
        for segment, part in enumerate(self.parts):
            cursor = part / "cursor-track.json"
            if cursor.exists():
                for point in json.loads(cursor.read_text())["samples"]:
                    samples.append({**point, "time": point["time"] + offset, "segment": segment})
            offset += float(probe(part / names[0])["format"]["duration"])
        with tempfile.TemporaryDirectory(dir=self.directory) as tmp:
            for name in names:
                manifest = Path(tmp) / "parts.txt"
                manifest.write_text(
                    "".join(f"file '../{(part / name).relative_to(self.directory)}'\n" for part in self.parts)
                )
                output = Path(tmp) / name
                run(FFMPEG + ["-f", "concat", "-safe", "0", "-i", manifest, "-c", "copy", output])
                probe(output)
            if self.journal:
                self.journal.publishing([Path(tmp) / name for name in names])
            for name in names:
                (Path(tmp) / name).replace(self.directory / name)
        if samples:
            (self.directory / "cursor-track.json").write_text(json.dumps(dict(version=2, samples=samples)))
        for part in self.parts[1:]:
            for name in [*names, "cursor-track.json", CURSOR]:
                (part / name).unlink(missing_ok=True)
            part.rmdir()


@cache
def supports_input_queue_size():
    help_text = run(["ffmpeg", "-hide_banner", "-h", "full"])
    return any(b"demuxer" in line for line in help_text.splitlines() if line.startswith(b"-thread_queue_size"))


class CapturePart:
    def __init__(self, *, root, request, portal, audio, on_time, on_stop):
        crop = portal_crop(region=request.get("region"), size=getattr(portal, "size", None)) if portal else ""
        target = request.get("screen", "desktop")
        self.cursor = CursorTrack(target, region=request.get("region")) if target and not portal else None
        cameras = {
            name: camera_format(dict(request, camera=device), preview=False)
            for name, device in camera_devices(request).items()
        }
        inputs = source_args(
            request,
            camera_modes=cameras,
            pipe=0 if portal else None,
            separate_cursor=bool(self.cursor and self.cursor.available),
        )
        stamp = datetime.datetime.now().strftime("%Y-%m-%dT%H-%M-%S")
        self.directory = root / f"take-{stamp}-{uuid.uuid4().hex[:8]}"
        self.directory.mkdir(parents=True)
        self.source = None
        if portal:
            self.source = portal.stream(request["fps"])
        elif self.cursor and target.startswith("window:") and not request.get("region"):
            if not self.cursor.available:
                raise ValueError("Restore the selected window and try again.")
            owner = (request.get("display") or {}).get("owner")
            if owner and self.cursor.source.get("owner") != owner:
                raise ValueError("The selected window changed. Choose the window again.")
            canvas = request.setdefault("_windowCanvas", dict(self.cursor.source))
            self.cursor.source = canvas
            source, options = isolated_window(
                target=target, area=canvas, fps=request.get("fps", 30), preview=False
            )
            self.source = subprocess.Popen(
                source, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE
            )
            inputs["screen.mp4"] = [*options, "-i", "pipe:0"]
        elif self.cursor and request.get("excludeWindow") and not target.startswith("window:"):
            if not self.cursor.available:
                raise ValueError("This desktop did not report the size of the selected display.")
            source, options = composite_source(
                window=request["excludeWindow"], area=self.cursor.source, fps=request.get("fps", 30), preview=False
            )
            self.source = subprocess.Popen(source, stdout=subprocess.PIPE)
            inputs["screen.mp4"] = [*options, "-i", "pipe:0"]
        if self.source:
            fd = self.source.stdout.fileno()
            inputs["screen.mp4"][-1] = f"pipe:{fd}"
        self.request = request
        videos = {name: source for name, source in inputs.items() if name.endswith(".mp4")}
        sounds = {name: source for name, source in inputs.items() if name.endswith(".m4a")}
        self.files = [self.directory / name for name in videos]
        args = FFMPEG[:-1] + ["-stdin", "-progress", "pipe:1", "-stats_period", "0.12"]
        for source in videos.values():
            if supports_input_queue_size():
                args += ["-thread_queue_size", "4"]
            args += source
        for index, file in enumerate(self.files):
            args += ["-map", f"{index}:0"]
            args += [
                "-vf",
                (crop if file.name == "screen.mp4" else "") + "pad=ceil(iw/2)*2:ceil(ih/2)*2",
                "-fps_mode",
                "cfr",
                "-r",
                str(request.get("fps", 30)),
                "-c:v",
                "libx264",
                "-preset",
                "veryfast",
                "-tune",
                "zerolatency",
                "-pix_fmt",
                "yuv420p",
            ]
            if file.name.startswith("camera"):
                camera = cameras.get(file.name)
                scale = min(2.5, max(0.5, float(request.get("cameraScale", 1))))
                floor = min(45000000, max(0, int(request.get("cameraFloor", 0))))
                if camera and floor:
                    pixels = camera["width"] * camera["height"]
                    rate = request.get("fps", 30)
                    estimate = min(60000000, pixels * rate * (0.07 if rate > 30 else 0.1))
                    bitrate = max(floor, int(estimate * scale))
                else:
                    bitrate = camera["bitrate"] if camera else floor
                args += ["-b:v", str(bitrate)] if bitrate else ["-crf", "16"]
            elif request.get("screenBitrate"):
                bitrate = min(90000000, max(400000, int(request["screenBitrate"])))
                args += ["-b:v", str(bitrate)]
            args += [
                "-g",
                str(request.get("fps", 30)),
                "-movflags",
                "+frag_keyframe+empty_moov+default_base_moof",
                "-flush_packets",
                "1",
                file,
            ]
        self.live_folder = None
        self.monitor_files = {}
        self.monitor_inputs = {Path(name).stem: mode for name, mode in cameras.items() if mode}
        if "screen.mp4" in videos:
            display = request.get("region") or request.get("_windowCanvas") or request.get("display") or {}
            if not request.get("region") and portal and portal.size:
                display = dict(width=portal.size[0], height=portal.size[1])
            self.monitor_inputs["screen"] = display
        monitor = request.get("monitorRecording") is True
        for index, name in enumerate(videos):
            screen = name == "screen.mp4"
            if not monitor and not (request.get("readsScreen") and screen):
                continue
            if self.live_folder is None:
                self.live_folder = tempfile.TemporaryDirectory(
                    prefix="blitz-live-", dir="/dev/shm" if os.access("/dev/shm", os.W_OK) else None
                )
            latest = Path(self.live_folder.name) / Path(name).with_suffix(".jpg")
            if monitor:
                self.monitor_files[name] = latest
            scale = r"scale=w=min(iw\,1600):h=min(ih\,1080):force_original_aspect_ratio=decrease"
            step = "0.055" if monitor else "1"
            sample = rf"select=isnan(prev_selected_t)+gte(t-prev_selected_t\,{step}),"
            args += [
                "-map",
                f"{index}:0",
                "-vf",
                (crop if screen else "") + sample + scale,
                "-fps_mode",
                "vfr",
                "-threads",
                "1",
                "-f",
                "image2",
                "-q:v",
                "4",
                "-update",
                "1",
                "-atomic_writing",
                "1",
                str(latest),
            ]
        self.errors = tempfile.TemporaryFile()
        self.audio = audio
        self.stopping = False
        try:
            if self.audio:
                self.audio.resume(sounds)
            elif sounds:
                self.audio = AudioCapture(
                    sources=sounds, directory=self.directory, live_notes=request.get("liveNotes", False)
                )
            self.started = time.monotonic()
            if self.audio:
                self.audio.start(self.started)
            guard = Path(__file__).with_name("preview")
            if guard.is_file():
                args = [guard, "--record", str(os.getpid()), *args[1:]]
            self.process = subprocess.Popen(
                args,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=self.errors,
                pass_fds=(fd,) if self.source else (),
            )
        except Exception:
            if self.audio:
                if audio:
                    self.audio.pause()
                else:
                    self.audio.close()
            if self.source:
                self.source.kill()
                self.source.wait()
                self.source.stdout.close()
                self.close_window()
            self.errors.close()
            raise
        if self.source:
            self.source.stdout.close()
        if self.cursor:
            self.cursor.start(self.started, directory=self.directory)
        ready = threading.Event()
        self.has_video = False
        self.elapsed = 0

        def progress():
            try:
                for line in self.process.stdout:
                    if not line.startswith(b"frame="):
                        continue
                    frames = int(line.partition(b"=")[2])
                    if frames <= 0:
                        continue
                    self.has_video = True
                    self.elapsed = frames / request.get("fps", 30)
                    ready.set()
                    peak = self.audio.advance(self.elapsed) if self.audio else 0
                    on_time(seconds=self.elapsed, peak=peak)
                    if self.audio and self.audio.interrupted and not self.stopping:
                        on_stop()
                        break
            finally:
                if self.has_video and not self.stopping and not (self.audio and self.audio.interrupted):
                    on_stop()
                ready.set()

        self.reader = threading.Thread(target=progress, daemon=True)
        self.reader.start()
        if not ready.wait(12) or not self.has_video or self.process.poll() is not None:
            try:
                self.finish()
            finally:
                if self.audio and not audio:
                    self.audio.close()
            raise RuntimeError("No screen frames received. Check the selected inputs.")

    def close_window(self):
        if self.source and self.request.get("_windowCanvas"):
            self.source.stdin.close()
            self.source.stderr.close()

    def finish(self):
        self.stopping = True
        if self.audio:
            self.audio.pause()
        if self.cursor:
            self.cursor.finish(self.directory)
        if self.source and self.source.poll() is None:
            self.source.send_signal(signal.SIGINT)
            try:
                self.source.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.source.kill()
                self.source.wait()
        self.close_window()
        if self.process.poll() is None:
            try:
                self.process.stdin.write(b"q\n")
                self.process.stdin.flush()
                self.process.wait(timeout=15)
            except BrokenPipeError:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.reader.join()
        if self.live_folder:
            self.live_folder.cleanup()
            self.live_folder = None
        self.process.stdin.close()
        self.process.stdout.close()
        self.errors.seek(0)
        error = self.errors.read().decode(errors="replace")
        self.errors.close()
        if self.process.returncode:
            raise RuntimeError(error[-500:] or "Capture failed")
        if self.audio:
            duration = float(probe(self.files[0])["format"]["duration"])
            self.audio.advance(duration, final=True)
        for file in self.files:
            probe(file)


def levels(path):
    if not path:
        raise ValueError("Recording has no audio")
    filters = (
        "aformat=sample_rates=48000:channel_layouts=stereo,asetnsamples=n=2400:p=0,"
        "astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=RMS_level,"
        "ametadata=mode=print:key=lavfi.astats.Overall.RMS_level:file=-"
    )
    raw = run(FFMPEG + ["-i", path, "-vn", "-af", filters, "-f", "null", "-"])
    result = [
        round(max(-90.0, min(0.0, float(line.partition(b"=")[2]))), 1)
        for line in raw.splitlines()
        if line.startswith(b"lavfi.astats.Overall.RMS_level=")
    ]
    if not result:
        raise ValueError("Could not read the recording’s audio levels.")
    return result


def expression(*, segments, index, clock):
    def branch(*, lower, upper):
        if upper == lower + 1:
            return segments[lower][1][index]
        middle = (lower + upper) // 2
        left = branch(lower=lower, upper=middle)
        right = branch(lower=middle, upper=upper)
        return f"if(lt({clock},{segments[middle][0]}),{left},{right})"

    return branch(lower=0, upper=len(segments))


def camera_position(*, style, x, width, canvas, offset):
    if (
        not style.get("smartCamera")
        or not style.get("screenEnabled")
        or style["screenW"] < 0.7
        or width >= canvas / 2
    ):
        return str(x)
    segments = []
    for event in style.get("zoomEvents", []):
        begin, peak, release, end = [
            float(event[key]) - offset for key in ("startTime", "peakStart", "peakEnd", "endTime")
        ]
        if end <= 0:
            continue
        right = (x + width / 2) > canvas / 2
        if right != (float(event["centerX"]) >= 0.5):
            continue
        ramp = f"clip(min((t-{begin})/{max(0.001, peak - begin)},({end}-t)/{max(0.001, end - release)}),0,1)"
        travel = canvas - width - 2 * x
        segments.append((begin, [f"{x}+{travel}*(st(0,{ramp});ld(0)*ld(0)*(3-2*ld(0)))"]))
    segments.sort(key=lambda item: item[0])
    return expression(segments=segments, index=0, clock="t") if segments else str(x)


def keyed_zoom(*, keys, width, height, fps, offset):
    segments = []
    for index, key in enumerate(keys):
        target = keys[min(index + 1, len(keys) - 1)]
        start = float(key["time"]) - offset
        span = float(target["time"]) - float(key["time"])
        t = f"clip((it-({start:.9f}))/{max(0.0001, span):.9f},0,1)"
        if span <= 0.0001:
            t = "1"
        elif target["easing"] == "easeInOut":
            t = f"(st(0,{t});ld(0)*ld(0)*(3-2*ld(0)))"

        def properties(value):
            amount = float(value["amount"])
            x, y = [float(value["position"][axis]) for axis in ("x", "y")]
            if not (0 <= amount <= 0.75 and abs(x) <= 1 and abs(y) <= 1):
                raise ValueError("Invalid zoom keyframe")
            return amount, x, y

        fields = []
        for a, b in zip(properties(key), properties(target)):
            fields.append(f"({a:.9f}+({b - a:.9f})*{t})" if a != b else f"({a:.9f})")
        segments.append((start, fields))
    amount, x, y = [expression(segments=segments, index=i, clock="it") for i in range(3)]
    return (
        f"fps={fps},zoompan=z='1/(1-{amount})':x='iw*(1-1/zoom)*(1+{x})/2'"
        f":y='ih*(1-1/zoom)*(1+{y})/2':d=1:s={width}x{height}:fps={fps}"
    )


def click_zoom(*, events, width, height, fps, offset=0):
    segments = []
    for event in events:
        start, peak, release, end, scale, x, y = (
            float(event[key])
            for key in ("startTime", "peakStart", "peakEnd", "endTime", "targetScale", "centerX", "centerY")
        )
        if not (0 <= start <= peak <= release <= end and 1 <= scale <= 4 and 0 <= x <= 1 and 0 <= y <= 1):
            raise ValueError("Invalid click zoom event")
        start, peak, release, end = [t - offset for t in (start, peak, release, end)]
        ramp = f"clip(min((it-{start})/{max(0.001, peak - start)},({end}-it)/{max(0.001, end - release)}),0,1)"
        weight = f"(st(0,{ramp});ld(0)*ld(0)*(3-2*ld(0)))"
        segments.append(
            (
                start,
                [
                    f"1/(1-{1 - 1 / scale:.9f}*{weight})",
                    f"0.5+({x - 0.5:.7f})*{weight}",
                    f"0.5+({y - 0.5:.7f})*{weight}",
                ],
            )
        )
    segments.sort(key=lambda segment: segment[0])

    z, cx, cy = [expression(segments=segments, index=i, clock="it") for i in range(3)]
    return (
        f"fps={fps},zoompan=z='{z}':x='iw*({cx})-iw/zoom/2':y='ih*({cy})-ih/zoom/2'"
        f":d=1:s={width}x{height}:fps={fps}"
    )


def background_key(style):
    if "backgroundImage" in style:
        return (Path(style["backgroundImage"]), round(float(style.get("backgroundBlur", 0)), 6))
    return style.get("backgroundStyle", 0)


def animation_clock(*, start, removed):
    elapsed = start
    offsets = []
    for cut in removed:
        a, b = float(cut["start"]), float(cut["end"])
        if b <= start:
            elapsed -= b - a
        else:
            offsets.append(f"-clip(t-({a - start:.9f}),0,{b - a:.9f})")
    return f"(t+{elapsed:.9f}{''.join(offsets)})"


def background(*, inputs, args, index, w, h, fps, duration, clock):
    if isinstance(index, tuple):
        path, blur = index
        if (
            path.parent.name != "Backgrounds"
            or not path.is_absolute()
            or path.suffix.lower() not in {".jpg", ".jpeg", ".png"}
            or str(uuid.UUID(path.stem)) != path.stem.lower()
            or blur not in (0, 0.012, 0.035)
            or not path.is_file()
            or path.is_symlink()
            or path.parent.is_symlink()
        ):
            raise ValueError("Check the background image in this recording.")
        slot = len(inputs)
        inputs[f"backdrop{slot}"] = slot
        args += ["-f", "image2", "-pattern_type", "none", "-framerate", str(fps), "-i", path]
        effect = f"gblur=sigma={blur * max(w, h)}:steps=3," if blur else ""
        return (
            f"[{slot}:v]crop=w='min(iw,round(ih*{w}/{h}))':h='min(ih,round(iw*{h}/{w}))':exact=1,"
            f"scale={w}:{h},format=yuv420p,setsar=1,{effect}loop=loop=-1:size=1:start=0,"
            f"setpts=N/({fps}*TB),trim=duration={duration}"
        )
    if not isinstance(index, int) or not (-16777216 <= index <= 44 or 106 <= index <= 111 or 120 <= index <= 140):
        raise ValueError("Unsupported canvas background")
    if index <= 0:
        rgb = max(0, -1 - index)
        return f"color=c=0x{rgb:06x}:s={w}x{h}:r={fps}:d={duration}"
    if index < 5:
        index = [5, 6, 7, 8, 10][index]
    aspect = 2 if w == h else int(w < h)
    path = GRADIENTS / f"{index}-{aspect}.jpg"
    if not path.is_file():
        raise FileNotFoundError("The canvas background is missing. Reinstall BlitzRecorder.")
    slot = len(inputs)
    inputs[f"backdrop{slot}"] = slot
    args += ["-framerate", str(fps), "-i", path]
    if index >= 106:
        tile_w, tile_h = [(128, 72), (72, 128), (96, 96)][aspect]
        frame = f"mod(floor(12*{clock}+0.00001),96)"
        return (
            f"[{slot}:v]loop=loop=-1:size=1:start=0,setpts=N/({fps}*TB),trim=duration={duration},"
            f"crop={tile_w}:{tile_h}:'mod({frame},12)*{tile_w}':'floor({frame}/12)*{tile_h}',"
            f"scale={w}:{h}:flags=bicubic,format=yuv420p,setsar=1"
        )
    return (
        f"[{slot}:v]scale={w}:{h},format=yuv420p,setsar=1,loop=loop=-1:size=1:start=0,"
        f"setpts=N/({fps}*TB),trim=duration={duration}"
    )


def compose_backgrounds(*, graph, inputs, args, intervals, w, h, fps, duration, clock):
    base = "base"
    for i, (code, ranges) in enumerate(intervals.items()):
        image = background(inputs=inputs, args=args, index=code, w=w, h=h, fps=fps, duration=duration, clock=clock)
        if i == 0:
            graph.append(f"{image}[{base}]")
            continue
        enabled = "+".join(f"gte(t,{begin})*lt(t,{end})" for begin, end in ranges)
        graph.append(f"{image}[backdrop{i}]")
        graph.append(f"[{base}][backdrop{i}]overlay=enable='{enabled}'[base{i}]")
        base = f"base{i}"
    return base


def privacy_layers(*, graph, source, stream, style, start):
    for index, mask in enumerate(style.get("masks", [])):
        if mask.get("source", "canvas") != source:
            continue
        x, y, mw, mh = [max(0.0, min(1.0, float(mask[field]))) for field in ("x", "y", "width", "height")]
        left = f"trunc(iw*{x}/2)*2"
        top = f"trunc(ih*{y}/2)*2"
        width = f"ceil(iw*{min(1.0, x + mw)}/2)*2-({left})"
        height = f"ceil(ih*{min(1.0, y + mh)}/2)*2-({top})"
        begin, end = float(mask.get("start", 0)), float(mask.get("end", 0))
        if end > 0 and end <= start:
            continue
        enabled = f"gte(t,{begin - start})"
        if end > 0:
            enabled += f"*lt(t,{end - start})"
        name = f"privacy{source}{index}_{len(graph)}"
        gate = f":enable='{enabled}'"
        if mask.get("style") == "blur":
            graph.append(f"{stream}split=2[{name}base][{name}region]")
            graph.append(f"[{name}region]crop={width}:{height}:{left}:{top},gblur=sigma=24:steps=3[{name}blur]")
            graph.append(
                f"[{name}base][{name}blur]overlay={left.replace('iw', 'main_w')}:{top.replace('ih', 'main_h')}{gate}[{name}]"
            )
        else:
            graph.append(f"{stream}drawbox=x={left}:y={top}:w={width}:h={height}:color=black:t=fill{gate}[{name}]")
        stream = f"[{name}]"
    return stream


def caption_manifest(*, directory, layer):
    name = layer["folder"]
    if name != ".captions-" + str(uuid.UUID(name.removeprefix(".captions-"))).upper():
        raise ValueError("Invalid caption folder")
    folder = Path(directory) / name
    if folder.is_symlink() or not folder.is_dir():
        raise ValueError("The caption folder is missing.")
    entries = ["ffconcat version 1.0"]
    end = 0

    def append(*, index, seconds):
        path = folder / f"{index}.png"
        if path.is_symlink() or not path.is_file():
            raise ValueError("Missing caption image")
        entries.extend([f"file {index}.png", "option framerate 1000", f"duration {seconds:.6f}"])

    for index, span in enumerate(layer["spans"], start=1):
        begin, finish = span["start"], span["end"]
        if not (end <= begin < finish < 1e8):
            raise ValueError("Invalid caption time")
        if begin > end:
            append(index=0, seconds=begin - end)
        append(index=index, seconds=finish - begin)
        end = finish
    append(index=0, seconds=1)
    manifest = folder / "frames.ffconcat"
    with manifest.open("x", encoding="ascii") as output:
        output.write("\n".join(entries) + "\n")
    return manifest


def title_images(*, graphics, folder):
    images = []
    total = 0
    for index, item in enumerate(graphics):
        png = base64.b64decode(item["png"], validate=True)
        if png[:8] != b"\x89PNG\r\n\x1a\n" or png[12:16] != b"IHDR":
            raise ValueError("Text could not be rendered.")
        width = int.from_bytes(png[16:20], "big")
        height = int.from_bytes(png[20:24], "big")
        total += width * height
        if not (0 < width <= 8192 and 0 < height <= 8192 and total <= 64 * 1024 * 1024):
            raise ValueError("Reduce the text size or export resolution.")
        path = Path(folder) / f"title-{index}.png"
        path.write_bytes(png)
        images.append({**item, "path": path})
    return images


def audio_edits(*, graph, inputs, removed, start):
    mixer = f"{''.join(inputs)}amix=inputs={len(inputs)}:duration=longest,aresample=48000"
    offset = round(48000 * start)
    cuts = []
    for item in removed:
        first = max(0, round(48000 * item["start"]) - offset)
        last = round(48000 * item["end"]) - offset
        if last <= first:
            continue
        if cuts and first <= cuts[-1][1]:
            cuts[-1] = (cuts[-1][0], max(last, cuts[-1][1]))
        else:
            cuts.append((first, last))
    if not cuts:
        graph.append(f"{mixer},asetpts=N/SR/TB[recorded]")
        return
    times = "|".join(str(n) for cut in cuts for n in cut if n > 0)
    chunks = [f"[slice{n}]" for n in range(len(cuts) * 2 + 1) if n or cuts[0][0]]
    graph.append(f"{mixer},asegment=samples={times}{''.join(chunks)}")
    kept = []
    for n, segment in enumerate(chunks, start=int(cuts[0][0] == 0)):
        if n % 2:
            graph.append(f"{segment}anullsink")
        else:
            kept.append(f"[kept{n}]")
            graph.append(f"{segment}asetpts=N/SR/TB{kept[-1]}")
    graph.append(f"{''.join(kept)}concat=n={len(kept)}:v=0:a=1,asetpts=N/SR/TB[recorded]")


def audio_gain(*, style, key, start):
    gain = min(2, max(0, float(style.get(key + "Volume", 1))))
    source = "Microphone" if key == "microphone" else "System Audio"
    regions = []
    offset = round(48000 * start)
    for region in style.get("audioRegions", []):
        if region["source"] != source or region["end"] <= start:
            continue
        first = max(0, round(48000 * region["start"]) - offset)
        last = round(48000 * region["end"]) - offset
        level = float(region["volume"])
        if not (0 <= level <= 1) or (regions and first < regions[-1][1]):
            raise ValueError("Invalid audio range")
        if first < last:
            regions.append((first, last, level))
    if not regions:
        return f"volume={gain}"

    def expression(items):
        if not items:
            return "1"
        middle = len(items) // 2
        first, last, level = items[middle]
        before = expression(items[:middle])
        after = expression(items[middle + 1 :])
        return f"if(lt(n,{first}),{before},if(lt(n,{last}),{level},{after}))"

    return f"aresample=48000,aeval='val(ch)*{gain}*{expression(regions)}':c=same"


def music_gain(style):
    ranges = []
    volume = float(style["musicVolume"])
    if not 0 <= volume <= 1:
        raise ValueError("Invalid music volume")
    for item in style.get("musicDucking", []):
        start, end = [round(48000 * float(item[key])) for key in ("start", "end")]
        if not 0 <= start < end <= 86400 * 48000 or (ranges and start < ranges[-1][1]):
            raise ValueError("Invalid music fade")
        ranges.append((start, end))
    if not ranges:
        return f"volume={volume}"

    def envelope(items):
        if not items:
            return "1"
        middle = len(items) // 2
        start, end = items[middle]
        release = max(min(start + 3840, end), end - 12000)
        attack = max(48, min(3840, end - start))
        duration = max(48, end - release)
        ramp = f"1-0.75*min(1,min((n-{start})/{attack},({end}-n)/{duration}))"
        if release == end:
            ramp = f"1-0.75*(n-{start})/{attack}"
        return (
            f"if(lt(n,{start}),{envelope(items[:middle])},if(lt(n,{end}),{ramp},{envelope(items[middle + 1 :])}))"
        )

    return f"aeval='val(ch)*{volume}*({envelope(ranges)})':c=same"


def export_format(style):
    extension = style.get("outputFormat", "mp4")
    bitrate = style.get("audioBitrate", 192000)
    if extension not in ("mov", "mp4", "m4v") or bitrate not in (96000, 192000, 256000, 320000):
        raise ValueError("Choose a supported file format and audio quality.")
    return extension, "ipod" if extension == "m4v" else extension, bitrate


def export_speed(style):
    value = style.get("exportSpeed", 1)
    if type(value) not in (float, int) or not 1 <= value <= 2 or abs(round(value * 10) - value * 10) > 0.00001:
        raise ValueError("Choose an export speed from 1.0 to 2.0.")
    return value


def encoding_args(style):
    codec = style.get("videoCodec", "h264")
    bitrate = str(max(400000, min(80000000, int(style.get("videoBitrate", 8000000)))))
    if codec == "prores":
        if style.get("outputFormat") != "mov":
            raise ValueError("ProRes requires a MOV file.")
        return ["-c:v", "prores_ks", "-profile:v", "2", "-pix_fmt", "yuv422p10le", "-threads:v", "4"]
    if codec == "hevc":
        return [
            "-c:v",
            "libx265",
            "-tag:v",
            "hvc1",
            "-b:v",
            bitrate,
            "-preset",
            "veryfast",
            "-x265-params",
            "pools=4:frame-threads=2:log-level=error",
            "-pix_fmt",
            "yuv420p",
        ]
    if codec != "h264":
        raise ValueError("Choose a supported encoding profile.")
    return ["-c:v", "libx264", "-b:v", bitrate, "-preset", "veryfast", "-pix_fmt", "yuv420p"]


def render_args(
    *, take, style, timeline, preview=False, start=0, still=False, live=None, speed=1, monitor=1, graphics=()
):
    if not preview:
        speed, monitor = export_speed(style), 1
    elif live or still:
        speed = monitor = 1
    width, height = (int(style[key]) for key in ("canvasWidth", "canvasHeight"))
    if not (2 <= width <= 7680 and 2 <= height <= 7680 and width * height <= 7680 * 4320):
        raise ValueError("Invalid canvas size")
    ratio = min(1, 1280 / max(width, height)) if preview else 1
    w, h = [max(2, round(value * ratio / 2) * 2) for value in (width, height)]
    fps = 15 if preview else style.get("exportFps", 30)
    if fps not in (15, 24, 30, 60):
        raise ValueError("Unsupported export frame rate")
    args = FFMPEG + ["-filter_complex_threads", "2"]
    inputs = {}
    duration = max(1 / fps, timeline["takeDuration"] - start)
    scenes = style.get("segments") or [dict(time=0, style=style)]
    if any("transition" in part for part in scenes):
        scenes = list(transitions.sections(scenes=scenes, start=start, duration=duration, fps=fps, still=still))

    def feed(key, layout):
        if key == "screen":
            return key
        angle = layout.get(key + "Angle", 1 if key == "camera" else 2)
        return "camera" if angle == 1 else f"camera-{angle}"

    video_keys = {"screen": None}
    for section in scenes:
        layout = section["style"]
        for key in ("camera", "secondCamera"):
            if layout.get(key + "Enabled", key == "camera"):
                video_keys[feed(key, layout)] = None
    for key in (*video_keys, "microphone", "systemAudio"):
        if live:
            source = live.get(key + ".mp4")
            if source and (key != "screen" or style.get("screenEnabled", True)):
                inputs[key] = len(inputs)
                args += source
            continue
        path = take.get(key + "Path")
        if not path or (
            key in ("microphone", "systemAudio") and (still or not monitor or not style.get(key + "Volume", 1))
        ):
            continue
        inputs[key] = len(inputs)
        args += ["-ss", str(start), "-i", path]
    graph = []
    intervals = {}
    layers = []
    for i, segment in enumerate(scenes):
        begin = max(0, segment["time"] - start)
        end = scenes[i + 1]["time"] - start if i + 1 < len(scenes) else duration
        if end <= 0 or (still and begin > 0):
            continue
        intervals.setdefault(background_key(segment["style"]), []).append((begin, end))
        for key in segment["style"].get("layerOrder", ["screen", "camera"]):
            layout = segment["style"]
            if key not in ("screen", "camera", "secondCamera") or not layout.get(key + "Enabled", True):
                continue
            role = feed(key, layout)
            if role in inputs:
                layers.append((key, layout, begin, end if len(scenes) > 1 else None))
            elif role.startswith("camera-"):
                raise ValueError(
                    f"Camera {role.split('-')[1]} is missing. Restore the track or choose another angle."
                )
    if not layers and not any(section["style"].get("pauseMessage") for section in scenes):
        raise ValueError("Enable a recorded video source before exporting or playing.")
    background_time = (
        animation_clock(start=start, removed=timeline["removedRanges"])
        if any(isinstance(code, int) and code >= 106 for code in intervals)
        or any("motion" in part["style"] for part in scenes)
        else "t"
    )
    base = compose_backgrounds(
        graph=graph,
        inputs=inputs,
        args=args,
        intervals=intervals,
        w=w,
        h=h,
        fps=fps,
        duration=duration,
        clock=background_time,
    )
    for index, part in enumerate(scenes):
        if not (effect := part["style"].get("motion")):
            continue
        prior = background_key(effect["from"])
        if prior == background_key(part["style"]):
            continue
        image = background(
            inputs=inputs, args=args, index=prior, w=w, h=h, fps=fps, duration=duration, clock=background_time
        )
        begin = max(0, part["time"] - start)
        end = scenes[index + 1]["time"] - start if index + 1 < len(scenes) else duration
        p = transitions.phase(effect=effect, clock="T")
        graph.append(f"{image}[old{index}]")
        graph.append(
            f"[{base}][old{index}]blend=all_expr='B+(A-B)*{p}':enable='gte(t,{begin})*lt(t,{end})'[fade{index}]"
        )
        base = f"fade{index}"
    for key in video_keys:
        slots = [f"[input{i}]" for i, layer in enumerate(layers) if feed(layer[0], layer[1]) == key]
        if not slots:
            continue
        stream = f"[{inputs[key]}:v]"
        if start > 0 and not live:
            initial = f"[aligned{inputs[key]}]"
            graph.append(f"{stream}setpts=PTS-STARTPTS{initial}")
            stream = initial
        if live and key == "screen" and style.get("regionFilter"):
            graph.append(f"{stream}{style['regionFilter']}setsar=1[area]")
            stream = "[area]"
        chain = privacy_layers(
            graph=graph, source="screen" if key == "screen" else "camera", stream=stream, style=style, start=start
        )
        if key == "screen" and (overlay := style.get("cursorOverlay")):
            chain += f"setpts=PTS+{start}/TB,ass={overlay},setpts=PTS-{start}/TB,"
        mattes = [
            f"[portrait{i}]"
            for i, layer in enumerate(layers)
            if layer[0] == "camera" and feed(layer[0], layer[1]) == key and layer[1].get("cameraHeadroom", 0) > 0
        ]
        if mattes:
            if not (PORTRAIT / "blitzportrait.so").is_file() or not (PORTRAIT / "selfie.onnx").is_file():
                raise ValueError(
                    "Camera background removal is unavailable. Reinstall BlitzRecorder to restore the model."
                )
            index = inputs[key]
            graph.append(f"{chain}split[image{index}][subject{index}]")
            chain = f"[image{index}]"
            graph.append(
                f"[subject{index}]scale=256:256:flags=bilinear,format=bgra,frei0r=filter_name=blitzportrait,"
                f"format=gray,split={len(mattes)}{''.join(mattes)}"
            )
        if len(slots) > 1:
            graph.append(f"{chain}split={len(slots)}{''.join(slots)}")
        else:
            graph.append(f"{chain}null{slots[0]}")
    for index, (key, layer_style, begin, end) in enumerate(layers):
        stream = f"[input{index}]"
        graph, base = add_layer(
            graph=graph,
            base=base,
            style=layer_style,
            key=key,
            index=index,
            begin=begin,
            end=end,
            stream=stream,
            live=live,
            start=start,
            ratio=ratio,
            w=w,
            h=h,
            fps=fps,
        )
    for index, item in enumerate(graphics):
        slot = len(inputs)
        inputs[f"text{index}"] = slot
        args += ["-framerate", str(fps), "-i", item["path"]]
        start_time, end_time, fade = [float(item[key]) for key in ("start", "end", "fade")]
        if not (0 <= start_time < end_time < 1e8 and 0 <= fade < 1e6):
            raise ValueError("Check text start, end and fade.")
        x, y = int(item["x"]), int(item["y"])
        if abs(x) > w or abs(y) > h:
            raise ValueError("Check the text position.")
        enabled = f"gte(t,{start_time})*lt(t,{end_time})"
        bitmap = f"[{slot}:v]format=rgba"
        if fade:
            fade = min(fade, (end_time - start_time) / 2)
            bitmap += f",loop=loop=-1:size=1:start=0,setpts=N/({fps}*TB),trim=duration={end_time}"
            bitmap += (
                f",fade=t=in:st={start_time}:d={fade}:alpha=1,fade=t=out:st={end_time - fade}:d={fade}:alpha=1"
            )
        graph.append(f"{bitmap}[title{index}]")
        graph.append(f"[{base}][title{index}]overlay=x={x}:y={y}:enable='{enabled}'[titled{index}]")
        base = f"titled{index}"
    if not preview and (layer := style.get("captionLayer")):
        x, y = int(layer["x"]), int(layer["y"])
        if not (0 <= x < w and 0 <= y < h):
            raise ValueError("Invalid caption placement")
        manifest = caption_manifest(directory=take["directory"], layer=layer)
        slot = len(inputs)
        args += ["-f", "concat", "-safe", "0", "-i", manifest]
        graph.append(f"[{slot}:v]format=rgba[caption]")
        graph.append(f"[{base}][caption]overlay=x={x}:y={y}:eof_action=pass[captioned]")
        base = "captioned"
    removed = [
        f"gte(t,{r['start'] - start})*lt(t,{r['end'] - start})"
        for r in timeline["removedRanges"]
        if r["end"] > start
    ]
    selection = "1" if still or not removed else "not(" + "+".join(removed) + ")"
    video = [f"select='{selection}'"]
    if not preview and speed != 1:
        video.append(f"select='gte(n,floor(selected_n*{speed}+0.5))'")
    video.append(f"setpts=N/({fps}*TB)")
    protected = privacy_layers(graph=graph, source="canvas", stream=f"[{base}]", style=style, start=start)
    if preview and not still and (not live or not layers):
        video.append(f"realtime=speed={speed}")
    graph.append(f"{protected}{','.join(video)}[video]")
    audio = []
    for key in ("microphone", "systemAudio"):
        if key in inputs:
            gain = audio_gain(style=style, key=key, start=start)
            graph.append(f"[{inputs[key]}:a]{gain}[{key}]")
            audio.append(f"[{key}]")
    if audio:
        audio_edits(graph=graph, inputs=audio, removed=timeline["removedRanges"], start=start)
        audio = ["[recorded]"]
    if not still and monitor and style.get("musicPath") and style["musicVolume"] > 0:
        music_source = len(inputs)
        offset = max(0, start - sum(max(0, min(start, r["end"]) - r["start"]) for r in timeline["removedRanges"]))
        total = timeline["editedDuration"]
        remaining = max(1 / fps, total - offset)
        seek = (round(offset * 48000) % style["musicFrames"]) / 48000
        args += ["-stream_loop", "-1", "-ss", f"{seek:.8f}", "-i", style["musicPath"]]
        graph.append(
            f"[{music_source}:a]atrim=duration={remaining},asetpts=N/SR/TB+{offset}/TB,"
            f"afade=t=out:st={max(0, total - 0.75)}:d={min(0.75, total)},"
            f"{music_gain(style)},asetpts=N/SR/TB[music]"
        )
        audio.append("[music]")
    if audio:
        graph.append(
            f"{''.join(audio)}amix=inputs={len(audio)}:duration=longest:normalize=0"
            + (",atempo=2,atempo=1.25" if speed == 2.5 else f",atempo={speed}" if speed != 1 else "")
            + (f",apad,atrim=duration={timeline['editedDuration'] / speed}" if not preview and speed != 1 else "")
            + (f",volume={monitor}" if monitor != 1 else "")
            + "[audio]"
        )
    args += ["-filter_complex", ";".join(graph), "-map", "[video]"]
    if preview:
        if still:
            args += ["-frames:v", "1"]
        args += ["-f", "image2pipe", "-vcodec", "mjpeg", "-q:v", "5", "pipe:1"]
        if audio:
            args += ["-map", "[audio]", "-f", "pulse", "BlitzRecorder"]
    else:
        _, container, bitrate = export_format(style)
        if audio:
            args += ["-map", "[audio]", "-c:a", "aac", "-b:a", str(bitrate)]
        if container == "ipod" and style.get("videoCodec") == "hevc":
            container = "mp4"
            args += ["-brand", "M4V "]
        args += [
            "-t",
            str(timeline["editedDuration"] / speed),
            *encoding_args(style),
            "-movflags",
            "+faststart",
            "-f",
            container,
        ]
    return args


def add_layer(*, graph, base, style, key, index, begin, end, stream, live, start, ratio, w, h, fps):
    x, y, sw, sh = [round(style[key + axis] * size / 2) * 2 for axis, size in zip("XYWH", (w, h, w, h))]
    if not (2 <= sw <= w * 2 and 2 <= sh <= h * 2):
        raise ValueError("Invalid layer dimensions")
    motion = None
    if effect := style.get("motion"):
        motion = transitions.layer_motion(effect=effect, key=key, width=w, height=h, fps=fps)
    clock = start + (motion["offset"] if motion else 0)
    events = style.get("zoomEvents") if key == "screen" else None
    keys = style.get("zoomKeyframes") if key == "screen" else None
    zoom = min(2.5, max(1, style.get("zoomScale", 1))) if key == "screen" and not (events or keys) else 1
    tw, th = round(sw * zoom / 2) * 2, round(sh * zoom / 2) * 2
    filters = [f"scale={tw}:{th}:force_original_aspect_ratio=increase", f"crop={tw}:{th}", "setsar=1"]
    if motion and motion["uv"]:
        filters = [motion["uv"], f"scale={tw}:{th}", "setsar=1"]
    elif uv := style.get(key + "UV"):
        ux, uy, uw, uh = [float(uv[k]) for k in ("x", "y", "width", "height")]
        if not (0 <= ux < 1 and 0 <= uy < 1 and 0 < uw <= 1 and 0 < uh <= 1):
            raise ValueError("Invalid source crop")
        filters = [f"crop=iw*{uw}:ih*{uh}:iw*{ux}:ih*{uy}:exact=1", f"scale={tw}:{th}", "setsar=1"]
    if motion:
        filters.insert(0, motion["begin"])
    if keys:
        filters.append(keyed_zoom(keys=keys, width=sw, height=sh, fps=fps, offset=clock))
    elif events:
        filters.append(click_zoom(events=events, width=sw, height=sh, fps=fps, offset=clock))
    elif zoom > 1:
        cx, cy = [style.get("zoomCenter" + axis, 0.5) for axis in "XY"]
        filters.append(f"crop={sw}:{sh}:{round(cx * tw - sw / 2)}:{round(cy * th - sh / 2)}")
    headroom = float(style.get("cameraHeadroom", 0)) if key == "camera" else 0
    if headroom:
        if headroom != 1 and not (0.1 <= headroom <= 0.45):
            raise ValueError("Invalid camera pop out height.")
        matte_filters = list(filters)
        if not (style.get(key + "UV") or (motion and motion["uv"])):
            matte_filters = [f"scale={tw}:{th}", "setsar=1"]
            if motion:
                matte_filters.insert(0, motion["begin"])
        if headroom < 1:
            matte_filters.append(f"drawbox=y={round(sh * headroom) + 2}:h=ih:color=black:t=fill")
        graph.append(f"[portrait{index}]{','.join(matte_filters)},format=gray[person{index}]")
    if key in ("camera", "secondCamera") and style.get(key + "Look"):
        table = Path(style[key + "Look"])
        if (
            not table.is_absolute()
            or table.suffix != ".cube"
            or not table.parent.name.startswith("BlitzRecorder-Color-")
            or not table.is_file()
            or table.is_symlink()
            or table.parent.is_symlink()
            or table.resolve().parent.parent != Path(tempfile.gettempdir()).resolve()
            or str(uuid.UUID(table.stem)).lower() != table.stem.lower()
        ):
            raise ValueError("This camera look could not be loaded.")
        location = str(table).replace("\\", "\\\\").replace(":", "\\:").replace("'", r"\\\'")
        filters.append(f"lut3d=file='{location}':interp=trilinear")
    elif key == "camera":
        warmth = style.get("camWarmth", 0) * 0.14
        gain = 2 ** style.get("camExposure", 0)
        if warmth or gain != 1:
            filters.append(f"colorchannelmixer=rr={gain * (1 + warmth)}:gg={gain}:bb={gain * (1 - warmth)}")
        filters.append(
            f"eq=contrast={1 + style.get('camContrast', 0) * 0.5}:saturation={1 + style.get('camSaturation', 0)}"
        )
    name = f"{key}{index}"
    gate = f":enable='gte(t,{begin})*lt(t,{end})'" if end is not None else ""
    graph.append(f"{stream}{','.join(filters)}[{name}]")
    layer = name
    circle = key == "camera" and style.get("cameraShape")
    radius = min(sw / 2, sh / 2, max(0, style.get(key + "CornerRadius", 0) * ratio))
    shadow = headroom < 1 and style.get(key + "ShadowEnabled", style.get("shadowEnabled", False))
    left = camera_position(style=style, x=x, width=sw, canvas=w, offset=start) if key == "camera" else str(x)
    opacity = min(1.0, max(0.0, style.get(key + "Opacity", 1)))
    top = str(y)
    if motion:
        left = motion["x"] if left == str(x) else f"({left})-{x}+{motion['x']}"
        top = motion["y"]
    if (
        headroom
        or radius
        or circle
        or shadow
        or opacity < 1
        or (motion and effect["from"].get(key + "Opacity", 1) < 1)
    ):
        if headroom == 1:
            edge = "1"
        elif headroom > 0:
            limit = round(sh * headroom)
            radius = min(radius, (sh - limit) / 2)
            edge = (
                f"{radius}-hypot(max(0,abs(X+.5-W/2)-W/2+{radius}),"
                f"max(0,abs(Y+.5-(H+{limit})/2)-(H-{limit})/2+{radius}))"
                if radius
                else f"Y+.5-{limit}"
            )
            edge = f"min(Y+.5-{limit},{edge})"
        elif circle:
            edge = "min(W,H)/2-hypot(X+.5-W/2,Y+.5-H/2)"
        else:
            edge = (
                (f"{radius}-hypot(max(0,abs(X+.5-W/2)-W/2+{radius}),max(0,abs(Y+.5-H/2)-H/2+{radius}))")
                if radius
                else "1"
            )
        mask_alpha = 1 if headroom else opacity
        mask = (
            f"color=black:s={sw}x{sh}:r=1:d=1,format=gray,geq=lum='{round(255 * mask_alpha)}*clip({edge}+.5,0,1)'"
        )
        if motion:
            length = motion["frames"] / fps
            moving_alpha = 1 if headroom else motion["alpha"]
            mask = f"color=black:s={sw}x{sh}:r={fps}:d={length:.8f},format=gray,geq=lum='255*{moving_alpha}*clip({edge}+.5,0,1)'"
        if shadow:
            pad = max(4, round(28 * ratio / 2) * 2)
            move_shadow = ""
            if motion:
                move_shadow = f",scale=w='2*round(({motion['w']}+{2 * pad})/2)':h='2*round(({motion['h']}+{2 * pad})/2)':eval=frame,setsar=1,{motion['end']}"
            graph += [
                f"{mask},split[{name}mask][{name}shade]",
                f"[{name}shade]pad=iw+{pad * 2}:ih+{pad * 2}:{pad}:{pad}:black,"
                f"gblur=sigma={pad / 3},lut=y=val*0.52[{name}blur]",
                f"color=black:s={sw + pad * 2}x{sh + pad * 2}:r={fps if motion else 1}:d={motion['frames'] / fps if motion else 1}[{name}black]",
                f"[{name}black][{name}blur]alphamerge{move_shadow}[{name}shadow]",
                f"[{base}][{name}shadow]overlay='{left}-{pad}':'{top}-{pad}+{round(pad * 0.4)}'{gate}[{name}back]",
            ]
            base = name + "back"
        else:
            graph.append(f"{mask}[{name}mask]")
        matte = f"[{name}mask]"
        if headroom:
            combine = "multiply" if headroom == 1 else "lighten"
            scale = (
                f",geq=lum='lum(X,Y)*({motion['alpha']})'"
                if motion
                else f",lut=y=val*{opacity}"
                if opacity < 1
                else ""
            )
            graph.append(f"[person{index}]{matte}blend=all_mode={combine}{scale}[{name}alpha]")
            matte = f"[{name}alpha]"
        graph.append(f"[{name}]{matte}alphamerge[{name}masked]")
        layer = name + "masked"
    if motion:
        graph.append(f"[{layer}]{motion['scale']},{motion['end']}[{name}moving]")
        layer = name + "moving"
    eof = "endall" if live else "repeat"
    graph.append(f"[{base}][{layer}]overlay='{left}':'{top}':eof_action={eof}{gate}[{name}out]")
    base = name + "out"
    return graph, base


def prepare_filters(*, args, folder):
    index = args.index("-filter_complex")
    if len(args[index + 1]) > 64000:
        graph = Path(folder) / "render.ffgraph"
        graph.write_text(args[index + 1])
        options = run(FFMPEG + ["-h", "full"])
        option = "-filter_complex_script" if b"-filter_complex_script" in options else "-/filter_complex"
        args[index : index + 2] = [option, graph]


def export(*, take, style, timeline, progress=None, graphics=()):
    if timeline["editedDuration"] <= 0:
        raise ValueError("The entire recording is cut.")
    directory = Path(take["directory"])
    duration = timeline["editedDuration"] / export_speed(style)
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        images = title_images(graphics=graphics, folder=tmp)
        args = render_args(take=take, style=style, timeline=timeline, graphics=images)
        extension, _, _ = export_format(style)
        output = Path(tmp) / f"export.{extension}"
        prepare_filters(args=args, folder=tmp)
        with (
            tempfile.TemporaryFile() as errors,
            subprocess.Popen(
                args + ["-progress", "pipe:1", output], stdout=subprocess.PIPE, stderr=errors, cwd=directory
            ) as process,
        ):
            for line in process.stdout:
                if progress and line.startswith(b"out_time_us="):
                    value = line.strip().split(b"=")[1]
                    if value.isdigit():
                        progress(min(0.99, int(value) / 1e6 / duration))
            if process.wait():
                errors.seek(0)
                raise RuntimeError(errors.read().decode(errors="replace")[-500:] or "Export failed")
        info = probe(output)
        if abs(float(info["format"]["duration"]) - duration) > 0.25:
            raise ValueError("Export duration differs from the edited timeline")
        video = next(stream for stream in info["streams"] if stream["codec_type"] == "video")
        if video["codec_name"] != style.get("videoCodec", "h264"):
            raise ValueError("The export did not use the requested video codec.")
        fps = round(Fraction(video["avg_frame_rate"]))
        index = 1
        while True:
            destination = directory / (f"export.{extension}" if index == 1 else f"export-{index}.{extension}")
            try:
                try:
                    os.link(output, destination)
                except FileExistsError:
                    raise
                except OSError:
                    with destination.open("xb") as target, output.open("rb") as source:
                        try:
                            shutil.copyfileobj(source, target)
                        except OSError:
                            destination.unlink(missing_ok=True)
                            raise
                break
            except FileExistsError:
                index += 1
    return dict(
        outputPath=str(destination),
        encoder={"h264": "H.264", "hevc": "HEVC", "prores": "ProRes 422"}[video["codec_name"]],
        width=video["width"],
        height=video["height"],
        framesPerSecond=fps,
        duration=float(info["format"]["duration"]),
        videoBitrate=style.get("videoBitrate", 8000000),
    )


def frames(process):
    pending = bytearray()
    while chunk := process.stdout.read1(65536):
        pending.extend(chunk)
        while (end := pending.find(b"\xff\xd9")) >= 0:
            jpeg = pending[: end + 2]
            del pending[: end + 2]
            yield "data:image/jpeg;base64," + base64.b64encode(jpeg).decode()
