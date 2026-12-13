import base64
import datetime
import json
import subprocess
import tempfile
import uuid
from fractions import Fraction
from pathlib import Path

from media import FFMPEG, probe, run


def read(path):
    return json.loads(path.read_text()) if path.exists() else {}


def update(path, **values):
    state = {**read(path), **values}
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as file:
        json.dump(state, file, indent=2, allow_nan=False)
    Path(file.name).replace(path)


def project(directory):
    return Path(directory) / "project.blitzrecorder.json"


def decode_audio(*, source, target):
    run(
        FFMPEG
        + [
            "-i",
            source,
            "-map",
            "0:a:0",
            "-vn",
            "-map_metadata",
            "-1",
            "-fflags",
            "+bitexact",
            "-ar",
            "48000",
            "-ac",
            "2",
            "-c:a",
            "pcm_s16le",
            target,
        ]
    )
    size = target.stat().st_size
    with target.open("rb") as audio:
        header = audio.read(44)
    if size <= 44 or header[36:40] != b"data" or int.from_bytes(header[40:44], "little") != size - 44:
        raise ValueError("Could not decode this audio track.")


class VoiceFiles:
    def __init__(self, take):
        self.directory = take["directory"]
        self.source = Path(take["microphonePath"])
        self.cache = tempfile.TemporaryDirectory(prefix="blitzrecorder-voice-", dir="/tmp")
        self.tracks = {}
        self.preview = ""

    def fingerprint(self):
        info = self.source.stat()
        return (info.st_size, info.st_mtime_ns)

    def use(self, *, take, token):
        if not token:
            return take
        match = self.tracks.get(token)
        if (
            not match
            or take["directory"] != self.directory
            or match[1] != self.fingerprint()
            or not match[0].is_file()
        ):
            raise ValueError("The processed voice is unavailable. Reopen this recording and try again.")
        return dict(take, microphonePath=str(match[0]))

    def prepare(self, *, request, progress):
        strength = request["strength"]
        normalize = request["normalizesSpeech"]
        enhance = request["enhancesVoice"]
        method = request.get("method", "noiseFilter")
        if method not in ("noiseFilter", "voiceIsolation"):
            raise ValueError("Choose a supported microphone cleanup method.")
        if (
            not isinstance(strength, (float, int))
            or not 0 <= strength <= 1
            or not all(isinstance(item, bool) for item in (normalize, enhance))
        ):
            raise ValueError("Invalid voice settings.")
        fingerprint = self.fingerprint()
        profile = (strength, normalize, enhance, method)
        for token, (path, stamp, options) in self.tracks.items():
            if stamp == fingerprint and profile == options and path.is_file():
                return dict(token=token)
        token = str(uuid.uuid4())
        target = Path(self.cache.name) / f"{token}.wav"
        with tempfile.TemporaryDirectory(dir=self.cache.name) as temp:
            raw = Path(temp) / "microphone.wav"
            result = Path(temp) / "voice.wav"
            decode_audio(source=self.source, target=raw)
            command = [
                Path(__file__).with_name("voice"),
                raw,
                result,
                str(strength),
                str(int(normalize)),
                str(int(enhance)),
                method,
            ]
            with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as process:
                try:
                    for line in process.stdout:
                        if not progress(float(line)):
                            raise ValueError("Voice processing cancelled.")
                except Exception:
                    if process.poll() is None:
                        process.terminate()
                    raise
                if process.wait() or not result.is_file() or result.stat().st_size != raw.stat().st_size:
                    raise ValueError("Could not process the microphone. Check free disk space.")
            if fingerprint != self.fingerprint():
                raise ValueError("The microphone recording changed during cleanup.")
            result.replace(target)
        self.tracks[token] = (target, fingerprint, profile)
        return dict(token=token)


def import_music(*, directory, source):
    if not source.is_file():
        raise ValueError("Choose an audio file.")
    name = f"music-{uuid.uuid4()}.wav"
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        target = Path(tmp) / name
        decode_audio(source=source, target=target)
        target.rename(directory / name)
    return dict(file=name, title=source.stem, volume=0.18, muted=False)


def source_frame(*, path, time):
    if not 0 <= time <= 864000:
        raise ValueError("Choose a frame within the recording.")
    data = run(
        FFMPEG
        + [
            "-threads",
            "2",
            "-ss",
            str(time),
            "-i",
            path,
            "-vf",
            "scale='min(iw,2560)':'min(ih,2560)':force_original_aspect_ratio=decrease",
            "-frames:v",
            "1",
            "-q:v",
            "2",
            "-f",
            "image2pipe",
            "-vcodec",
            "mjpeg",
            "-",
        ]
    )
    if not data:
        raise ValueError("This frame could not be read.")
    return dict(image="data:image/jpeg;base64," + base64.b64encode(data).decode())


def thumbnail(path, *, filmstrip=False):
    if not path:
        raise ValueError("This video track is unavailable.")
    size = "scale=256:144:force_original_aspect_ratio=decrease"
    if filmstrip:
        duration = float(probe(Path(path))["format"]["duration"])
        scale = "scale=96:54:force_original_aspect_ratio=increase,crop=96:54"
        if duration > 20:
            samples = []
            for index in range(14):
                sample = run(
                    FFMPEG
                    + [
                        "-threads",
                        "1",
                        "-ss",
                        str(index * duration / 14),
                        "-i",
                        path,
                        "-vf",
                        scale,
                        "-frames:v",
                        "1",
                        "-f",
                        "rawvideo",
                        "-pix_fmt",
                        "rgb24",
                        "-",
                    ]
                )
                if len(sample) != 96 * 54 * 3:
                    if not samples:
                        raise ValueError("Could not decode the first frame.")
                    sample = samples[-1]
                samples.append(sample)
            data = run(
                FFMPEG
                + [
                    "-f",
                    "rawvideo",
                    "-s",
                    "96x54",
                    "-pixel_format",
                    "rgb24",
                    "-i",
                    "-",
                    "-vf",
                    "tile=14x1",
                    "-frames:v",
                    "1",
                    "-f",
                    "image2pipe",
                    "-vcodec",
                    "mjpeg",
                    "-",
                ],
                input=b"".join(samples),
            )
            return dict(image="data:image/jpeg;base64," + base64.b64encode(data).decode(), filmstrip=True)
        size = f"fps=14/{duration}:round=up,{scale},tpad=stop_mode=clone:stop=14,tile=14x1"
    data = run(
        FFMPEG
        + ["-threads", "2", "-i", path, "-vf", size, "-frames:v", "1", "-f", "image2pipe", "-vcodec", "mjpeg", "-"]
    )
    return dict(image="data:image/jpeg;base64," + base64.b64encode(data).decode(), filmstrip=filmstrip)


def add_camera_angles(take):
    folder = Path(take["directory"])
    for file in folder.glob("camera-*.*"):
        if file.suffix.lower() not in (".mp4", ".mov") or file.is_symlink() or not file.is_file():
            continue
        angle = file.stem.removeprefix("camera-")
        if angle.isdecimal() and len(angle) <= 5 and int(angle) >= 2 and str(int(angle)) == angle:
            take.setdefault(file.stem + "Path", str(file))


def describe(take):
    result = {}
    for key in ("screen", "camera", *(k[:-4] for k in take if k.startswith("camera-") and k.endswith("Path"))):
        if not (path := take.get(key + "Path")):
            continue
        data = probe(Path(path))
        video = next(s for s in data["streams"] if s["codec_type"] == "video")
        result[key] = dict(
            width=video["width"],
            height=video["height"],
            fps=float(
                Fraction(video["r_frame_rate"] if video["r_frame_rate"] != "0/0" else video["avg_frame_rate"])
            ),
            duration=float(data["format"]["duration"]),
        )
    return result


def create_manifest(directory):
    sources = [
        dict(role=role, path=name)
        for name, role in (
            ("screen.mp4", "screen"),
            ("camera.mp4", "camera"),
            ("audio.m4a", "microphone"),
            ("system-audio.m4a", "systemAudio"),
        )
        if (directory / name).is_file()
    ]
    for prefix, start in (("microphone", 1), ("camera", 2)):
        while True:
            role = f"{prefix}-{start}"
            file = directory / (role + (".m4a" if prefix == "microphone" else ".mp4"))
            if not file.is_file():
                break
            sources.append(dict(role=role, path=file.name))
            start += 1
    update(
        directory / "take.json",
        id=str(uuid.uuid4()),
        createdAt=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    )
    update(project(directory), version=1, sources=sources, cuts=[])


def import_video(*, source, root):
    video = probe(source)
    if not any(s["codec_type"] == "video" for s in video["streams"]):
        raise ValueError("Choose a video to import.")
    destination = root / ("take-" + datetime.datetime.now().strftime("%Y-%m-%dT%H-%M-%S-") + uuid.uuid4().hex[:8])
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        directory = Path(tmp) / destination.name
        directory.mkdir()
        args = FFMPEG + [
            "-i",
            source,
            "-map",
            "0:v:0",
            "-c:v",
            "libx264",
            "-preset",
            "veryfast",
            "-vf",
            "pad=ceil(iw/2)*2:ceil(ih/2)*2",
            "-pix_fmt",
            "yuv420p",
            directory / "screen.mp4",
        ]
        if any(s["codec_type"] == "audio" for s in video["streams"]):
            args += [
                "-map",
                "0:a:0",
                "-ac",
                "2",
                "-ar",
                "48000",
                "-c:a",
                "aac",
                "-b:a",
                "192k",
                directory / "audio.m4a",
            ]
        run(args)
        create_manifest(directory)
        update(project(directory), title=source.stem)
        directory.rename(destination)
    return dict(takeDir=str(destination))


def import_videos(*, sources, root, engine):
    if len(sources) == 1:
        return import_video(source=Path(sources[0]), root=root)
    with tempfile.TemporaryDirectory(prefix=".BlitzRecorder-Import-", dir=root) as temp:
        stage = Path(temp)
        entries = []
        failed = 0
        for path in sources:
            source = Path(path)
            try:
                result = import_video(source=source, root=stage)
            except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
                failed += 1
                continue
            entries.append(dict(name=Path(result["takeDir"]).name, title=source.stem))
        if not entries:
            raise ValueError("Could not read the selected videos.")
        return engine(
            command="desktopImportBatch", root=str(root), stage=stage.name, entries=entries, failed=failed
        )
