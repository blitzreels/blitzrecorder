import json
import shutil
import subprocess
import sys
from pathlib import Path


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


def verify(*, folder, ffmpeg):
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
