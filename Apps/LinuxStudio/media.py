import array
import base64
import datetime
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import uuid

FFMPEG = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin"]
BACKDROPS = ["000000", "101014", "232831", "101832", "0a4336"]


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


def source_args(request):
    if os.environ.get("XDG_SESSION_TYPE") == "wayland" or not os.environ.get("DISPLAY"):
        raise RuntimeError("Screen recording requires an X11 session. You can still edit existing takes.")
    inputs = {"screen.mp4": ["-f", "x11grab", "-framerate", "30", "-i", os.environ["DISPLAY"]]}
    if request.get("camera"):
        inputs["camera.mp4"] = ["-f", "v4l2", "-i", "/dev/video0"]
    if request.get("mic"):
        inputs["audio.m4a"] = ["-f", "pulse", "-i", "default"]
    if request.get("systemAudio"):
        sink = run(["pactl", "get-default-sink"]).decode().strip()
        inputs["system-audio.m4a"] = ["-f", "pulse", "-i", sink + ".monitor"]
    return inputs


class Capture:
    def __init__(self, *, root, request):
        inputs = source_args(request)
        stamp = datetime.datetime.now().strftime("%Y-%m-%dT%H-%M-%S")
        self.directory = root / f"take-{stamp}-{uuid.uuid4().hex[:8]}"
        self.directory.mkdir(parents=True)
        self.files = [self.directory / name for name in inputs]
        args = FFMPEG[:-1] + ["-stdin", "-progress", "pipe:1", "-stats_period", "0.2"]
        for source in inputs.values():
            args += ["-thread_queue_size", "128", *source]
        for index, file in enumerate(self.files):
            args += ["-map", f"{index}:0"]
            if file.suffix == ".mp4":
                args += ["-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-c:v", "libx264",
                         "-preset", "veryfast", "-tune", "zerolatency", "-pix_fmt", "yuv420p"]
            else:
                args += ["-c:a", "aac", "-ar", "48000", "-b:a", "192k"]
            args += ["-movflags", "+frag_keyframe+empty_moov+default_base_moof", file]
        self.errors = tempfile.TemporaryFile()
        self.process = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.errors)
        ready = threading.Event()

        def progress():
            for line in self.process.stdout:
                if line.startswith(b"frame=") and int(line.split(b"=")[1]) > 0:
                    ready.set()
            ready.set()

        threading.Thread(target=progress, daemon=True).start()
        if not ready.wait(12) or self.process.poll() is not None:
            self.finish()
            raise RuntimeError("No screen frames received. Check the selected inputs.")

    def finish(self):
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
        self.process.stdin.close()
        self.process.stdout.close()
        self.errors.seek(0)
        error = self.errors.read().decode(errors="replace")
        self.errors.close()
        if self.process.returncode:
            raise RuntimeError(error[-500:] or "Capture failed")
        for file in self.files:
            probe(file)


def levels(path):
    if not path:
        return [], []
    raw = run(FFMPEG + ["-i", path, "-ac", "1", "-ar", "8000", "-f", "s16le", "-"])
    samples = array.array("h", raw)
    width = max(1, math.ceil(len(samples) / 160))
    peaks = [max(map(abs, samples[i:i+width])) / 32768 for i in range(0, len(samples), width)]
    db = []
    for i in range(0, len(samples), 400):
        block = samples[i:i+400]
        power = sum(v*v for v in block) / len(block) / (32768**2)
        db.append(10 * math.log10(max(1e-10, power)))
    return peaks, db


def click_zoom(*, events, width, height, fps):
    segments = []
    for event in events:
        start, peak, release, end, scale, x, y = (
            float(event[key]) for key in ("startTime", "peakStart", "peakEnd", "endTime",
                                          "targetScale", "centerX", "centerY"))
        if not (0 <= start <= peak <= release <= end and 1 <= scale <= 3 and 0 <= x <= 1 and 0 <= y <= 1):
            raise ValueError("Invalid click zoom event")
        ramp = f"clip(min((it-{start})/{max(.001, peak-start)},({end}-it)/{max(.001, end-release)}),0,1)"
        weight = f"(st(0,{ramp});ld(0)*ld(0)*(3-2*ld(0)))"
        segments.append((start, [f"{base}+({value-base:.6f})*{weight}" if value != base else str(base)
                                 for base, value in zip((1, .5, .5), (scale, x, y))]))
    segments.sort(key=lambda segment: segment[0])

    def expression(*, index, lower, upper):
        if upper == lower + 1:
            return segments[lower][1][index]
        middle = (lower + upper) // 2
        left = expression(index=index, lower=lower, upper=middle)
        right = expression(index=index, lower=middle, upper=upper)
        return f"if(lt(it,{segments[middle][0]}),{left},{right})"

    z, cx, cy = [expression(index=i, lower=0, upper=len(segments)) for i in range(3)]
    return (f"fps={fps},zoompan=z='{z}':x='iw*({cx})-iw/zoom/2':y='ih*({cy})-ih/zoom/2'"
            f":d=1:s={width}x{height}:fps={fps}")


def render_args(*, take, style, timeline, preview=False, start=0, still=False):
    width, height = (int(style[key]) for key in ("canvasWidth", "canvasHeight"))
    if not (2 <= width <= 7680 and 2 <= height <= 7680 and width * height <= 7680 * 4320):
        raise ValueError("Invalid canvas size")
    ratio = min(1, 960 / max(width, height)) if preview else 1
    w, h = [max(2, round(value * ratio / 2) * 2) for value in (width, height)]
    fps = 15 if preview else style.get("exportFps", 30)
    if fps not in (15, 24, 30, 60):
        raise ValueError("Unsupported export frame rate")
    args = FFMPEG + ["-filter_complex_threads", "2"]
    inputs = {}
    for key in ("screen", "camera", "microphone", "systemAudio"):
        path = take.get(key + "Path")
        if not path or (still and key in ("microphone", "systemAudio")):
            continue
        inputs[key] = len(inputs)
        args += ["-ss", str(start), "-i", path]
    duration = max(1 / fps, timeline["takeDuration"] - start)
    bg = BACKDROPS[style.get("backgroundStyle", 0)]
    graph = [f"color=c=0x{bg}:s={w}x{h}:r={fps}:d={duration}[base]"]
    base = "base"
    for key in ("screen", "camera"):
        if key not in inputs or not style.get(key + "Enabled", True):
            continue
        x, y, sw, sh = [round(style[key + axis] * size / 2) * 2
                        for axis, size in zip("XYWH", (w, h, w, h))]
        if not (2 <= sw <= w * 2 and 2 <= sh <= h * 2):
            raise ValueError("Invalid layer dimensions")
        events = style.get("zoomEvents") if key == "screen" and not preview else None
        zoom = min(2.5, max(1, style.get("zoomScale", 1))) if key == "screen" and not events else 1
        tw, th = round(sw * zoom / 2) * 2, round(sh * zoom / 2) * 2
        filters = [f"scale={tw}:{th}:force_original_aspect_ratio=increase", f"crop={tw}:{th}", "setsar=1"]
        if events:
            filters.append(click_zoom(events=events, width=sw, height=sh, fps=fps))
        elif zoom > 1:
            cx, cy = [style.get("zoomCenter" + axis, .5) for axis in "XY"]
            filters.append(f"crop={sw}:{sh}:{round(cx*tw-sw/2)}:{round(cy*th-sh/2)}")
        if key == "camera":
            warmth = style.get("camWarmth", 0) * .14
            gain = 2 ** style.get("camExposure", 0)
            if warmth or gain != 1:
                filters.append(f"colorchannelmixer=rr={gain*(1+warmth)}:gg={gain}:bb={gain*(1-warmth)}")
            filters.append(f"eq=contrast={1+style.get('camContrast',0)*.5}:saturation={1+style.get('camSaturation',0)}")
        graph.append(f"[{inputs[key]}:v]{','.join(filters)}[{key}]")
        layer = key
        circle = key == "camera" and style.get("cameraShape")
        radius = min(sw / 2, sh / 2, max(0, style.get(key + "CornerRadius", 0) * ratio))
        shadow = style.get("shadowEnabled", False)
        if radius or circle or shadow:
            if circle:
                edge = "min(W,H)/2-hypot(X+.5-W/2,Y+.5-H/2)"
            else:
                edge = (f"{radius}-hypot(max(0,abs(X+.5-W/2)-W/2+{radius}),"
                        f"max(0,abs(Y+.5-H/2)-H/2+{radius}))") if radius else "1"
            mask = f"color=black:s={sw}x{sh}:r=1:d=1,format=gray,geq=lum='255*clip({edge}+.5,0,1)'"
            if shadow:
                pad = max(4, round(28*ratio/2)*2)
                graph += [f"{mask},split[{key}mask][{key}shade]",
                          f"[{key}shade]pad=iw+{pad*2}:ih+{pad*2}:{pad}:{pad}:black,"
                          f"gblur=sigma={pad/3},lut=y=val*0.52[{key}blur]",
                          f"color=black:s={sw+pad*2}x{sh+pad*2}:r=1:d=1[{key}black]",
                          f"[{key}black][{key}blur]alphamerge[{key}shadow]",
                          f"[{base}][{key}shadow]overlay={x-pad}:{y-pad+round(pad*.4)}[{key}back]"]
                base = key + "back"
            else:
                graph.append(f"{mask}[{key}mask]")
            graph.append(f"[{key}][{key}mask]alphamerge[{key}masked]")
            layer = key + "masked"
        graph.append(f"[{base}][{layer}]overlay={x}:{y}:eof_action=repeat[{key}out]")
        base = key + "out"
    if base == "base":
        raise ValueError("Enable a recorded video source before exporting or playing.")
    removed = [f"gte(t,{r['start']-start})*lt(t,{r['end']-start})"
               for r in timeline["removedRanges"] if r["end"] > start]
    selection = "1" if still or not removed else "not(" + "+".join(removed) + ")"
    video = [f"select='{selection}'", f"setpts=N/({fps}*TB)"]
    if not preview and style.get("burnCaptions"):
        size = [16, 22, 30][style["captionSize"]]
        alignment = 8 if style["captionPosition"] else 2
        border = 3 if style["captionStyle"] else 1
        video.append(f"subtitles=captions.srt:force_style='FontSize={size},Alignment={alignment},BorderStyle={border}'")
    if preview and not still:
        video.append("realtime")
    graph.append(f"[{base}]{','.join(video)}[video]")
    audio = [f"[{inputs[k]}:a]" for k in ("microphone", "systemAudio") if k in inputs]
    if audio:
        graph.append(f"{''.join(audio)}amix=inputs={len(audio)}:duration=longest,aresample=48000,"
                     f"asetnsamples=n=480:p=0,aselect='{selection}',asetpts=N/SR/TB[audio]")
    args += ["-filter_complex", ";".join(graph), "-map", "[video]"]
    if preview:
        if still:
            args += ["-frames:v", "1"]
        args += ["-f", "image2pipe", "-vcodec", "mjpeg", "-q:v", "5", "pipe:1"]
        if audio:
            args += ["-map", "[audio]", "-f", "pulse", "BlitzRecorder"]
    else:
        if audio:
            args += ["-map", "[audio]", "-c:a", "aac", "-b:a", "192k"]
        args += ["-t", str(timeline["editedDuration"]), "-c:v", "libx264", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-movflags", "+faststart"]
    return args


def export(*, take, style, timeline):
    if timeline["editedDuration"] <= 0:
        raise ValueError("The entire recording is cut.")
    directory = Path(take["directory"])
    destination = directory / "export.mp4"
    args = render_args(take=take, style=style, timeline=timeline)
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        output = Path(tmp) / "export.mp4"
        index = args.index("-filter_complex")
        if len(args[index+1]) > 64000:
            graph = Path(tmp) / "render.ffgraph"
            graph.write_text(args[index+1])
            options = run(FFMPEG + ["-h", "full"])
            option = "-filter_complex_script" if b"-filter_complex_script" in options else "-/filter_complex"
            args[index:index+2] = [option, graph]
        run(args + [output], cwd=directory)
        info = probe(output)
        if abs(float(info["format"]["duration"]) - timeline["editedDuration"]) > .25:
            raise ValueError("Export duration differs from the edited timeline")
        output.replace(destination)
    return {"outputPath": str(destination), "encoder": "H.264"}


def frames(process):
    pending = bytearray()
    while chunk := process.stdout.read1(65536):
        pending.extend(chunk)
        while (end := pending.find(b"\xff\xd9")) >= 0:
            jpeg = pending[:end+2]
            del pending[:end+2]
            yield "data:image/jpeg;base64," + base64.b64encode(jpeg).decode()
