import json
import subprocess
import sys
from pathlib import Path


def checked(*args):
    return subprocess.check_output(args, timeout=60)


def inspect(path):
    data = checked("ffprobe", "-v", "error", "-show_streams", "-of", "json", path)
    stream = json.loads(data)["streams"][0]
    duration = float(stream["duration"])
    if not 3 < duration <= 12.5:
        raise ValueError(f"{path.name} has {duration} s of recoverable media")
    print(f"{path.name} retained {duration:.3f} s from 12 s before shutdown")
    return duration


def verify(folder):
    screen, audio = folder / "screen.mp4", folder / "audio.m4a"
    duration = min(inspect(screen), inspect(audio))
    ffmpeg = ["ffmpeg", "-v", "error", "-xerror", "-protocol_whitelist", "file"]
    pixels = checked(*ffmpeg, "-i", screen, "-vf", "scale=1:1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-")
    if len(pixels) < 3 * int(duration * 28) or min(pixels[1::3]) < 180:
        raise ValueError("No complete green frames were recovered")
    samples = checked(*ffmpeg, "-i", audio, "-ac", "1", "-ar", "16000", "-f", "u8", "-")
    if len(samples) < int(duration * 15800) or max(samples) < 148 or min(samples) > 108:
        raise ValueError("No audible samples were recovered")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
