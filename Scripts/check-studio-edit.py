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
if max(map(abs, samples[5750:8050]), default=1000) > 80:
    raise SystemExit("Muted microphone selection plays after the cut")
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
    red, green, blue = color(frame=frame, x=0, y=0)
    if not (blue > 140 and blue > red + 90 and green > 50):
        raise SystemExit(f"Missing Electric background on frame {frame} ({red}, {green}, {blue})")
    if difference(first=color(frame=frame, x=128, y=69), second=color(frame=frame, x=128, y=32)) < 80:
        raise SystemExit(f"Missing camera inset on frame {frame}")
row = [color(frame=f, x=11, y=26) for f in (4, 27, 46)]
if min(row[0]) < 185 or difference(first=row[0], second=row[1]) < 130 or difference(first=row[0], second=row[2]) > 75:
    raise SystemExit(f"Incorrect click zoom after the cut {list(map(list, row))}")
print("Verified 48 frames at 24 fps with the Electric background, camera inset, timed zoom and non-silent AAC before and after the edit")

if len(sys.argv) > 2:
    effects = Path(sys.argv[2])
    streams = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_streams", "-of", "json", effects
    ]))["streams"]
    if [stream["codec_type"] for stream in streams] != ["video"]:
        raise SystemExit("Muted recording includes an audio track")
    pixels = subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", effects, "-vf", "scale=160:90",
        "-pix_fmt", "rgb24", "-f", "rawvideo", "-"
    ])
    if len(pixels) != 48 * size:
        raise SystemExit("Unexpected frame count on the second export")
    for frame in range(48):
        if max(color(frame=frame, x=80, y=45)) > 25:
            raise SystemExit(f"Privacy mask is missing on frame {frame}")
    if difference(first=color(frame=5, x=17, y=27), second=color(frame=5, x=110, y=27)) < 100:
        raise SystemExit("Missing screen before scene switch")
    if difference(first=color(frame=31, x=17, y=27), second=color(frame=31, x=110, y=27)) > 45:
        raise SystemExit("Expected camera-only scene after the cut")
    region = subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", effects,
        "-vf", r"select=eq(n\,30)+eq(n\,46),crop=400:144:120:216",
        "-fps_mode", "passthrough", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"
    ])
    box = 400 * 144 * 3
    if len(region) != box * 2:
        raise SystemExit("Could not decode the full-resolution caption region")
    def white_pixels(offset):
        return sum(min(region[i:i+3]) >= 200 for i in range(offset, offset+box, 3))
    visible = white_pixels(0)
    expired = white_pixels(box)
    if visible < 100 or expired > 20:
        raise SystemExit(f"Wrong caption timing or rendering, {visible} white pixels during and {expired} after")
    print("Verified mute, privacy mask on all 48 frames, a timed scene switch and burnt-in caption")


if len(sys.argv) > 3:
    song = array.array("h", subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", sys.argv[3], "-ac", "1", "-ar", "8000", "-f", "s16le", "-"
    ]))
    if not 15500 <= len(song) <= 16500:
        raise SystemExit(f"Music has wrong length ({len(song)} samples)")
    reference = max(map(abs, samples[800:7200]))
    for start in (800, 3600, 5400, 7600):
        ratio = max(map(abs, song[start:start+1600])) / reference
        if not 0.44 < ratio < 0.76:
            raise SystemExit(f"Wrong music volume at {start/8000}s ({ratio:.2f} expected 0.6)")
    if max(map(abs, song[15600:])) > reference * 0.18:
        raise SystemExit("Expected music to fade out")
    print("Verified the re-opened music track across the cut, its 60% volume, and final fade")

    frames = subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", sys.argv[3], "-vf", "scale=160:90",
        "-pix_fmt", "rgb24", "-f", "rawvideo", "-"
    ])
    if len(frames) != 48 * size:
        raise SystemExit("Incorrect length after adding text")
    def center(frame):
        return [frames[j:j+3] for y in range(35, 55) for x in range(19, 141)
                for j in [frame*size+(160*y+x)*3]]

    def pink(frame):
        return sum(r > 160 and b > 140 and g < 95
                   for y in range(12, 28) for x in range(19, 78)
                   for r, g, b in [color(frame=frame, x=x, y=y)])

    def white(frame):
        return sum(min(pixel) > 168 for pixel in center(frame))

    pixels = frames
    red, green, blue = color(frame=24, x=80, y=18)
    if blue < 95 or blue < red + 25:
        raise SystemExit(f"Pause card exposed the source instead of its background ({red}, {green}, {blue})")
    if pink(7) < 10 or pink(24) > 5 or white(24) < 35 or white(43)>12:
        raise SystemExit(f"Text or pause card timing incorrect: {pink(7)}, {pink(24)}, {white(24)}, {white(43)}")
    for frame in (37, 43, 46):
        left = color(frame=frame, x=40, y=45)
        right = color(frame=frame, x=120, y=45)
        if left[2] < 180 or max(left[:2]) > 60 or difference(first=left,second=right) < 120:
            raise SystemExit(f"Camera angle mismatch on frame {frame}: {tuple(left)} / {tuple(right)}")
    print("Verified title before the cut, the pause card and the swapped cameras after it")


if len(sys.argv) > 4:
    cleaned = array.array("h", subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", sys.argv[4], "-ac", "1", "-ar", "8000", "-f", "s16le", "-"
    ]))
    if not 15500 <= len(cleaned) <= 16500 or max(map(abs, cleaned[5750:8050])) > 80:
        raise SystemExit("Voice cleanup changed the edit timing or restored a muted region")
    for start in [1200, 10000]:
        original = sum(value * value for value in samples[start:start + 3200])
        processed = sum(value * value for value in cleaned[start:start + 3200])
        level = (processed / original) ** .5
        if not .74 < level < .94:
            raise SystemExit(f"Unexpected Studio voice output at {start / 8000}s ({level:.3f} of the original)")
    print("Verified processed speech in the export while previewing Before, including the muted range")


if len(sys.argv) > 5:
    for source, brand in [(sys.argv[4], "qt"), (sys.argv[5], "M4V")]:
        result = json.loads(subprocess.check_output([
            "ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", source
        ]))
        if result["format"]["tags"]["major_brand"].strip() != brand:
            raise SystemExit(f"Wrong file format for {source}")
        streams = {stream["codec_type"]: stream for stream in result["streams"]}
        if streams["video"]["codec_name"] != "h264" or streams["audio"]["codec_name"] != "aac":
            raise SystemExit(f"Missing H.264 or AAC in {source}")
        if any(abs(float(track["duration"]) - 2) > 0.08 for track in streams.values()):
            raise SystemExit(f"Wrong stream duration in {source}")
        subprocess.run(["ffmpeg", "-v", "error", "-xerror", "-i", source, "-f", "null", "-"], check=True)
        print(f"Verified container, video and audio in {source} ({streams['audio']['bit_rate']} bps)")


    movie = subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", sys.argv[4], "-vf", "scale=160:90",
        "-pix_fmt", "rgb24", "-f", "rawvideo", "-"
    ])
    if len(movie) != 48 * 160 * 90 * 3:
        raise SystemExit("Unexpected number of frames in the MOV")

    def channel(*, frame, x, component):
        return movie[(frame * 90 * 160 + 45 * 160 + x) * 3 + component]

    for x, component in [(40, 0), (120, 2)]:
        start, middle, end = [channel(frame=frame, x=x, component=component) for frame in (34, 39, 45)]
        if not (start > middle + 12 and middle > end + 12):
            raise SystemExit(f"Camera did not fade into view at {x}: {start}, {middle}, {end}")
    print("Verified both camera transitions after the pause card")


    graded = subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", sys.argv[5], "-vf", "scale=160:90",
        "-pix_fmt", "rgb24", "-f", "rawvideo", "-"
    ])
    if len(graded) != len(movie):
        raise SystemExit("Color grading changed the number of frames")
    for frame in (45, 46, 47):
        left = (frame * 90 * 160 + 45 * 160 + 40) * 3
        right = left + 80 * 3
        original = movie[right:right+3]
        first = graded[right:right+3]
        second = graded[left:left+3]
        if max(original) - min(original) < 30 or max(first) - min(first) > 15 or min(first) < 20:
            raise SystemExit(f"Wrong camera look on frame {frame}: {tuple(original)} to {tuple(first)}")
        if second[2] < 180 or max(second[:2]) > 60:
            raise SystemExit(f"Look leaked to Camera 2 at frame {frame}: {tuple(second)}")
    print("Verified one camera in monochrome and one in color after swapping angles")
