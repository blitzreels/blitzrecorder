import array
import json
from fractions import Fraction
from pathlib import Path
import subprocess
import sys


path = Path(sys.argv[1])
info = json.loads(subprocess.check_output([
    "ffprobe", "-v", "error", "-show_streams", "-of", "json", path
]))
tracks = {stream["codec_type"]: stream for stream in info["streams"]}
video, audio = tracks["video"], tracks["audio"]
if (video["codec_name"], video["width"], video["height"], audio["codec_name"]) != ("h264", 640, 360, "aac"):
    raise SystemExit("Expected 640x360 H.264 and AAC")
if abs(float(Fraction(video["avg_frame_rate"])) - 24) > .05:
    raise SystemExit(f"Unexpected frame rate {video['avg_frame_rate']}")
for stream in (video, audio):
    if abs(float(stream["duration"]) - 2) > .08:
        raise SystemExit(f"Incorrect cut duration for {stream['codec_type']} {stream['duration']}")
decode = ["ffmpeg", "-v", "error", "-xerror", "-i", path]
samples = array.array("h", subprocess.check_output(decode + ["-ac", "1", "-ar", "8000", "-f", "s16le", "-"]))
for offset in (800, 8800):
    if max(map(abs, samples[offset:offset+6400]), default=0) < 500:
        raise SystemExit("Silent edit")
pixels = subprocess.check_output(decode + ["-vf", "scale=160:90", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"])
size = 160*90*3
if len(pixels) != 48*size:
    raise SystemExit(f"Expected 48 frames, decoded {len(pixels)//size}")


def color(*, frame, x, y):
    offset = frame*size + (160*y+x)*3
    return pixels[offset:offset+3]


def difference(*, first, second):
    return sum(abs(a-b) for a, b in zip(first, second))


for frame in (4, 27, 46):
    if difference(first=color(frame=frame, x=128, y=69), second=color(frame=frame, x=128, y=32)) < 80:
        raise SystemExit(f"Missing camera inset on frame {frame}")
row = [color(frame=f, x=11, y=26) for f in (4, 27, 46)]
if min(row[0]) < 185 or difference(first=row[0], second=row[1]) < 130 or difference(first=row[0], second=row[2]) > 75:
    raise SystemExit(f"Incorrect click zoom after the cut {list(map(list, row))}")
print("Verified 48 frames at 24 fps with camera inset, timed zoom and non-silent AAC before and after the edit")
