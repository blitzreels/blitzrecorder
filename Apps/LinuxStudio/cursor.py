import json
import math
from pathlib import Path

ARROW = "m 0 0 l 0 23 6 17 10 26 14 24 10 15 18 15 0 0"
CIRCLE = "m 0 20 b 0 9 9 0 20 0 31 0 40 9 40 20 40 31 31 40 20 40 9 40 0 31 0 20"
INK = {"graphite": "101010", "snow": "FFFFFF", "mint": "C2FF52"}


def timestamp(seconds):
    value = max(0, round(seconds * 100))
    return f"{value // 360000}:{value // 6000 % 60:02}:{value // 100 % 60:02}.{value % 100:02}"


def samples(directory):
    path = Path(directory) / "cursor-track.json"
    if not path.is_file() or path.is_symlink():
        return []
    try:
        track = json.loads(path.read_text())
        result = []
        for point in track["samples"]:
            x, y, t = (float(point[key]) for key in ("x", "y", "time"))
            if not all(map(math.isfinite, (x, y, t))) or t < 0:
                continue
            visible = point.get("visible", True) and 0 <= x <= 1 and 0 <= y <= 1
            rendered = track.get("version") == 2 and point.get("rendered", False)
            result.append(
                dict(
                    x=x,
                    y=y,
                    t=t,
                    visible=visible,
                    rendered=rendered,
                    click=point.get("clicked"),
                    segment=point.get("segment", 0),
                )
            )
        return sorted(result, key=lambda p: p["t"])
    except (OSError, KeyError, TypeError, ValueError):
        return []


def cursor_script(*, points, source, settings):
    height = 1080
    width = round(height * source["width"] / source["height"])
    ink = INK.get(settings.get("ink"), INK["graphite"])
    border = "FFFFFF" if ink == INK["graphite"] else "151515"
    scale = round(100 * min(3, max(0.5, float(settings.get("cursorScale", 1.5)))))
    commands = [
        "[Script Info]",
        "ScriptType: v4.00+",
        "ScaledBorderAndShadow: yes",
        f"PlayResX: {width}",
        f"PlayResY: {height}",
        "[V4+ Styles]",
        "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, "
        "Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, "
        "Alignment, MarginL, MarginR, MarginV, Encoding",
        "Style: Default,Sans,20,&H00FFFFFF,&H000000FF,&H00000000,&H90000000,0,0,0,0,100,100,0,0,1,1,0,7,0,0,0,1",
        "[Events]",
        "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text",
    ]

    def draw(*, layer, start, end, tags, shape):
        if timestamp(start) != timestamp(end):
            commands.append(
                f"Dialogue: {layer},{timestamp(start)},{timestamp(end)},Default,,0,0,0,,"
                + "{"
                + tags
                + r"\p1}"
                + shape
            )

    def position(i):
        point = points[i]
        window = [point]
        if settings.get("smoothed", True) and not point["click"]:
            window = [
                p
                for p in points[max(0, i - 4) : i + 5]
                if abs(p["t"] - point["t"]) < 0.065
                and p["visible"]
                and p["rendered"]
                and p["segment"] == point["segment"]
            ] or window
        return tuple(
            round(size * sum(p[axis] for p in window) / len(window))
            for axis, size in (("x", width), ("y", height))
        )

    last = None
    for i, point in enumerate(points):
        if i and points[i - 1]["segment"] != point["segment"]:
            last = None
        if not point["visible"]:
            last = None
            continue
        t = point["t"]
        if point["click"] and settings.get("emphasizesClicks", True):
            effect = settings.get("effect", "ring")
            x, y = round(point["x"] * width), round(point["y"] * height)
            tags = rf"\an5\pos({x},{y})\shad0\1c&HC2FF52&\3c&HC2FF52&\fad(25,210)"
            if effect == "halo":
                tags += r"\1a&H78&\bord0\blur8\fscx170\fscy170"
            else:
                tags += r"\1a&HFF&\bord3\fscx65\fscy65\t(0,420,\fscx140\fscy140)"
            for delay in [0, 0.16] if effect == "ripple" else [0]:
                draw(layer=0, start=t + delay, end=t + delay + 0.5, tags=tags, shape=CIRCLE)
        if not point["rendered"]:
            last = None
            continue
        end = points[i + 1]["t"] if i + 1 < len(points) else source["duration"]
        if last is None:
            last = position(i)
        target = last
        if (
            i + 1 < len(points)
            and points[i + 1]["visible"]
            and points[i + 1]["rendered"]
            and end - t < 0.15
            and points[i + 1]["segment"] == point["segment"]
        ):
            target = position(i + 1)
        tags = rf"\move({last[0]},{last[1]},{target[0]},{target[1]})\an7\bord1.5\shad1\1c&H{ink}&\3c&H{border}&\fscx{scale}\fscy{scale}"
        draw(layer=1, start=t, end=end, tags=tags, shape=ARROW)
        last = target if end - t < 0.15 else None
    return "\n".join(commands) + "\n"
