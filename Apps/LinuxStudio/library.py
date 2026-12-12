import base64
import datetime
import json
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


def import_music(*, directory, source):
    if not source.is_file():
        raise ValueError("Choose an audio file.")
    name = f"music-{uuid.uuid4()}.wav"
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        target = Path(tmp) / name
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
            raise ValueError("Could not import this music track.")
        target.rename(directory / name)
    return dict(file=name, title=source.stem, volume=0.18, muted=False)


def thumbnail(path, *, filmstrip=False):
    if not path:
        raise ValueError("This video track is unavailable.")
    size = "scale=256:144:force_original_aspect_ratio=decrease"
    if filmstrip:
        duration = float(probe(Path(path))["format"]["duration"])
        if duration < 90:
            size = (
                f"fps=14/{duration}:round=up,scale=96:54:force_original_aspect_ratio=increase,crop=96:54,tile=14x1"
            )
        else:
            filmstrip = False
    data = run(
        FFMPEG
        + ["-threads", "2", "-i", path, "-vf", size, "-frames:v", "1", "-f", "image2pipe", "-vcodec", "mjpeg", "-"]
    )
    return dict(image="data:image/jpeg;base64," + base64.b64encode(data).decode(), filmstrip=filmstrip)


def describe(take):
    result = {}
    for key in ("screen", "camera"):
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
            args += ["-map", "0:a:0", "-c:a", "aac", "-b:a", "192k", directory / "audio.m4a"]
        run(args)
        create_manifest(directory)
        update(project(directory), title=source.stem)
        directory.rename(destination)
    return dict(takeDir=str(destination))
