from math import ceil, isfinite


def phase(*, effect, clock):
    duration = float(effect["duration"])
    at = float(effect["at"])
    if not (0 < duration <= 60 and isfinite(at)):
        raise ValueError("Invalid transition timing.")
    ramp = f"clip((({clock})-({at:.9f}))/{duration:.9f},0,1)"
    curve = {
        "easeInOut": "ld(1)*ld(1)*(3-2*ld(1))",
        "quick": "ld(1)*ld(1)*(6-8*ld(1)+3*ld(1)*ld(1))",
        "glide": "ld(1)*ld(1)*ld(1)*(10+ld(1)*(6*ld(1)-15))",
        "linear": "ld(1)",
    }[effect["curve"]]
    return f"(st(1,{ramp});{curve})"


def mix(*, source, target, progress):
    if not (isfinite(source) and isfinite(target)):
        raise ValueError("Invalid transition position.")
    if source == target:
        return str(target)
    return f"({source:.9f}+({target - source:.9f})*{progress})"


def sections(*, scenes, start, duration, fps, still):
    for i, part in enumerate(scenes):
        at = float(part["time"])
        end = scenes[i + 1]["time"] if i + 1 < len(scenes) else start + duration
        if end <= start or (still and at > start):
            continue
        target = part["style"]
        if effect := part.get("transition"):
            finish = min(end, at + effect["duration"])
            if finish > start:
                before, after = effect["from"], effect["to"]
                switch = at + effect["duration"] * (0.385727568 if effect["curve"] == "quick" else 0.5)
                feeds = ("cameraAngle", "secondCameraAngle", "cameraHeadroom")
                changes = any(before.get(key) != after.get(key) for key in feeds)
                intervals = (
                    [(at, min(finish, switch), before), (switch, finish, after)]
                    if changes
                    else [(at, finish, after)]
                )
                for begin, until, active in intervals:
                    if until <= max(begin, start) or (still and begin > start):
                        continue
                    first = max(0, ceil((begin - start) * fps - 1e-6))
                    last = ceil((until - start) * fps - 1e-6)
                    if first >= last:
                        continue
                    moving = {**target, **after, **{key: active[key] for key in feeds if key in active}}
                    for look in ("cameraLook", "secondCameraLook"):
                        moving[look] = active.get(look)
                    moving["motion"] = {**effect, "at": at - start, "first": first, "last": last}
                    yield dict(time=begin, style=moving)
            at = finish
        if at < end and (not still or at <= start):
            yield dict(time=at, style=target)


def layer_motion(*, effect, key, width, height, fps):
    before, after = effect["from"], effect["to"]
    first = effect["first"]
    length = effect["last"] - first
    p = phase(effect=effect, clock="t")
    shifted = phase(effect=effect, clock=f"t+{first}/{fps}")

    def axis(name, extent, *, size=False):
        a, b = [round(layout[key + name] * extent / 2) * 2 for layout in (before, after)]
        if size and not (2 <= a <= 2 * extent and 2 <= b <= 2 * extent):
            raise ValueError("Invalid scene dimensions")
        value = mix(source=a, target=b, progress=shifted if size else p)
        return f"2*round(({value})/2)" if size else value

    x = axis("X", width)
    y = axis("Y", height)
    w = axis("W", width, size=True)
    h = axis("H", height, size=True)
    frame_size = f"scale=w='{w}':h='{h}':eval=frame,setsar=1"
    alpha = mix(
        source=before.get(key + "Opacity", 1),
        target=after.get(key + "Opacity", 1),
        progress=phase(effect=effect, clock=f"T+{first}/{fps}"),
    )
    source = before.get(key + "UV")
    target = after.get(key + "UV")
    perspective = ""
    if source and target and source != target:
        progress = phase(effect=effect, clock=f"(on-1+{first})/{fps}")
        corners = []
        for right, bottom in [(False, False), (True, False), (False, True), (True, True)]:
            for origin, edge, offset, factor in [("x", "width", right, "W"), ("y", "height", bottom, "H")]:
                a, b = [float(uv[origin]) + (float(uv[edge]) if offset else 0) for uv in (source, target)]
                if not (0 <= a <= 1.00001 and 0 <= b <= 1.00001):
                    raise ValueError("Invalid crop in transition")
                corners.append(f"'{factor}*{mix(source=a, target=b, progress=progress)}'")
        perspective = "perspective=" + ":".join(corners) + ":eval=frame"
    return dict(
        x=x,
        y=y,
        w=w,
        h=h,
        scale=frame_size,
        alpha=alpha,
        uv=perspective,
        begin=f"fps={fps},trim=start_frame={first}:end_frame={first + length},setpts=PTS-STARTPTS",
        end=f"tpad=start={first}:start_mode=add:color=black",
        offset=first / fps,
        frames=length,
    )
