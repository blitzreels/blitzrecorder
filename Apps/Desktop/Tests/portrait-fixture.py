import array
import json
import shutil
import subprocess
import sys
from pathlib import Path

from import_fixture import import_samples


def long_call(folder):
    sample = folder / "long"
    sample.mkdir(exist_ok=True)
    shutil.copyfile(folder / "screen.mp4", sample / "screen.mp4")
    words = [
        dict(
            text=f"example-{index}",
            startTime=index * 0.4,
            endTime=index * 0.4 + 0.39,
            confidence=0.98,
            source="systemAudio",
            speakerID="Guest",
        )
        for index in range(18000)
    ]
    content = {
        "id": "AACD74F9-E300-4364-A056-BA5CB33244E1",
        "version": 3,
        "duration": 7200,
        "mediaPath": "screen.mp4",
        "generatedAt": "2026-01-02T03:04:05Z",
        "confidence": 0.98,
        "text": " ".join(word["text"] for word in words),
        "speakers": [{"id": "Guest", "name": "", "context": "System audio"}],
        "segments": [],
        "words": words,
    }
    (sample / "transcript.json").write_text(json.dumps(content), encoding="utf-8")


def export_sample(*, folder, ffmpeg):
    sample = folder / "exports"
    copies = sample / "Copies"
    copies.mkdir(parents=True, exist_ok=True)
    (copies / "BlitzRecorder - Landscape.mp4").write_bytes(b"Keep this file")
    subprocess.run(
        [
            ffmpeg,
            "-y",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=0x203bdb:s=512x288:r=24:d=1",
            "-vf",
            "drawbox=x=0:y=0:w=iw:h=ih:color=0x18bf4f:t=fill:enable=gte(t\\,0.5)",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            str(sample / "screen.mp4"),
        ],
        check=True,
    )
    subprocess.run(
        [
            ffmpeg,
            "-y",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:sample_rate=48000:duration=1",
            "-c:a",
            "aac",
            "-b:a",
            "192k",
            str(sample / "audio.m4a"),
        ],
        check=True,
    )
    project = {
        "id": "export-check",
        "title": "Batch export",
        "version": 1,
        "sources": [{"role": "screen", "path": "screen.mp4"}, {"role": "microphone", "path": "audio.m4a"}],
    }
    (sample / "project.blitzrecorder.json").write_text(json.dumps(project), encoding="utf-8")


def verify_exports(*, folder, ffmpeg):
    sample = folder / "exports"
    copies = sample / "Copies"
    assert (copies / "BlitzRecorder - Landscape.mp4").read_bytes() == b"Keep this file"
    assert len(list(copies.glob("*"))) == 4, list(copies.iterdir())
    for name, copy, width, height in [
        ("export.mp4", "Landscape (2)", 512, 288),
        ("export-2.mp4", "Vertical", 288, 512),
        ("export-3.mp4", "Square", 288, 288),
        ("export.mov", None, 512, 288),
    ]:
        path = sample / name
        if copy:
            assert path.read_bytes() == (copies / f"BlitzRecorder - {copy}.mp4").read_bytes()
        video = subprocess.run(
            [ffmpeg, "-hide_banner", "-xerror", "-i", str(path), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=True,
        )
        log = video.stderr.decode(errors="replace")
        codec = "hevc" if copy else "prores"
        tag = "hvc1" if copy else "apcn"
        assert f"Video: {codec}" in log and tag in log and f"{width}x{height}" in log, log[:1200]
        frame_size = width * height * 3
        assert len(video.stdout) == 16 * frame_size, (name, len(video.stdout) / frame_size)
        for index in range(16):
            raw = video.stdout[index * frame_size : (index + 1) * frame_size]
            pixel = (height // 2 * width + width // 2) * 3
            red, green, blue = raw[pixel : pixel + 3]
            if index < 7:
                assert blue > 140 and blue - green > 80, (name, index, red, green, blue)
            elif index > 8:
                assert green > 130 and green - blue > 55, (name, index, red, green, blue)
            if index == 4:
                pink = sum(r > 160 and b > 110 and g < 95 for r, g, b in zip(raw[0::3], raw[1::3], raw[2::3]))
                assert (pink > 50) == (copy == "Vertical"), (name, pink)
        pcm = subprocess.check_output(
            [
                ffmpeg,
                "-v",
                "error",
                "-xerror",
                "-i",
                str(path),
                "-vn",
                "-ac",
                "1",
                "-ar",
                "48000",
                "-f",
                "s16le",
                "-",
            ]
        )
        samples = array.array("h", pcm)
        assert 30500 < len(samples) < 34500, (name, len(samples))
        middle = samples[4000:28000]
        cycles = sum(a < 0 <= b for a, b in zip(middle, middle[1:]))
        assert abs(cycles - 220) <= 3, (name, cycles)
    print("Three HEVC layouts and one ProRes 422 master kept their framing, titles, 1.5x speed and 440 Hz pitch")


def prepare(*, folder, ffmpeg):
    folder.mkdir(parents=True, exist_ok=True)
    still = Path(__file__).parent.parent / "ui/looks/original.jpg"
    for role, source in (
        ("screen", ["-f", "lavfi", "-i", "color=0x203bdb:s=512x288:r=24:d=1"]),
        ("camera", ["-loop", "1", "-framerate", "24", "-i", str(still)]),
    ):
        subprocess.run(
            [
                ffmpeg,
                "-v",
                "error",
                "-y",
                *source,
                "-t",
                "1",
                "-c:v",
                "libx264",
                "-pix_fmt",
                "yuv420p",
                str(folder / f"{role}.mp4"),
            ],
            check=True,
        )
    project = {
        "id": "person-test",
        "title": "Camera background",
        "version": 1,
        "sources": [{"role": role, "path": f"{role}.mp4"} for role in ["camera", "screen"]],
    }
    (folder / "project.blitzrecorder.json").write_text(json.dumps(project), encoding="utf-8")
    long_call(folder)
    export_sample(folder=folder, ffmpeg=ffmpeg)
    import_samples(folder=folder / "sync", ffmpeg=ffmpeg)


def verify(*, folder, ffmpeg):
    verify_exports(folder=folder, ffmpeg=ffmpeg)
    result = folder / "export.mp4"
    raw = subprocess.check_output(
        [
            ffmpeg,
            "-v",
            "error",
            "-i",
            str(result),
            "-vf",
            "scale=128:72",
            "-f",
            "rawvideo",
            "-pix_fmt",
            "rgb24",
            "-",
        ]
    )
    assert len(raw) == 128 * 72 * 3 * 24, len(raw)
    for frame in range(24):

        def sample(*, x, y):
            offset = ((frame * 72 + y) * 128 + x) * 3
            return list(raw[offset : offset + 3])

        for y in (8, 39):
            red, green, blue = sample(x=10, y=y)
            if frame < 12 and y > 15:
                assert red > 95 and red > blue - 25, (frame, red, green, blue)
            else:
                assert blue > 150 and blue - red > 110, (frame, red, green, blue)
        red, green, blue = sample(x=78, y=16)
        assert red > 85 and red > blue, (frame, red, green, blue)
    print("All 24 frames kept the person and used the selected camera background")


if __name__ == "__main__":
    action, path = sys.argv[1:3]
    binary = sys.argv[3] if len(sys.argv) > 3 else shutil.which("ffmpeg")
    {"prepare": prepare, "verify": verify}[action](folder=Path(path), ffmpeg=binary)
