import struct
import subprocess
import sys
from pathlib import Path


def read_screen(path):
    width, height = {
        "Recording": (352, 50),
        "Scenes": (386, 128),
        "Windows": (386, 330),
        "LiveNotes": (386, 472),
    }.get(path.stem, (1380, 860))
    with path.open("rb") as png:
        header = png.read(24)
        if not header.startswith(b"\x89PNG\r\n\x1a\n") or struct.unpack(">II", header[16:]) != (width, height):
            raise ValueError(f"{path} is missing the {width} by {height} viewport.")
    return subprocess.check_output(
        [
            "ffmpeg",
            "-v",
            "error",
            "-i",
            path,
            "-vf",
            "scale=345:215:flags=area",
            "-pix_fmt",
            "rgb24",
            "-f",
            "rawvideo",
            "-",
        ]
    )


def compare(*, windows, linux):
    limits = {
        "Recordings": 9,
        "Files": 9,
        "Selection": 9,
        "Timeline": 10,
        "Transcript": 12,
        "Transcription": 7,
        "Speakers": 7,
        "iPhone": 7,
        "PhoneEditor": 11,
        "WindowRecording": 12,
        "Windows": 13,
        "LiveNotes": 11,
        "CallNotes": 11,
        "Text": 12,
        "Formats": 11,
        "Crop": 12,
        "Color": 12,
        "Privacy": 10,
        "Background": 10,
        "Capture": 6,
        "Guides": 6,
        "Editor": 11,
        "Motion": 11,
        "Export": 8,
        "Advanced": 8,
        "BlitzReels": 8,
        "Settings": 8,
        "Shared": 7,
        "Cleanup": 11,
        "Layout": 11,
        "Audio": 9,
        "Voice": 10,
        "Angles": 10,
        "Recording": 10,
        "Scenes": 10,
        "Returned": 12,
        "Popout": 10,
        "Cutout": 10,
    }
    for screen, limit in limits.items():
        first, second = [read_screen(path / f"{screen}.png") for path in (windows, linux)]
        if len(first) != 345 * 215 * 3 or len(second) != len(first):
            raise ValueError(f"Unable to decode both screenshots of {screen}.")
        for picture in (first, second):
            if sum(value >= 120 for value in picture) < 350:
                raise ValueError(f"{screen} appears blank.")
        delta = [abs(a - b) for a, b in zip(first, second)]
        difference = sum(delta) / len(delta)
        print(f"{screen} mean channel difference {difference:.2f} on a 0–255 scale")
        if difference > limit:
            raise ValueError(f"Inspect both {screen} screenshots for layout or rendering differences.")


if __name__ == "__main__":
    compare(windows=Path(sys.argv[1]), linux=Path(sys.argv[2]))
