import json
import os
import re
import subprocess
import threading
import time
from pathlib import Path


def query(args):
    try:
        return subprocess.check_output(args, stderr=subprocess.DEVNULL, text=True, timeout=3).strip()
    except (OSError, subprocess.SubprocessError, UnicodeError):
        return ""


def x11():
    return os.environ.get("DISPLAY") and os.environ.get("XDG_SESSION_TYPE") != "wayland"


def window_catalog(*, focused=False):
    if not x11():
        return []
    from Xlib import X, Xatom, display

    connection = display.Display()
    try:
        root = connection.screen().root
        active = root.get_full_property(connection.intern_atom("_NET_ACTIVE_WINDOW"), Xatom.WINDOW)
        selected = active.value[0] if active and len(active.value) else None
        clients = root.get_full_property(connection.intern_atom("_NET_CLIENT_LIST_STACKING"), Xatom.WINDOW)
        if not clients:
            clients = root.get_full_property(connection.intern_atom("_NET_CLIENT_LIST"), Xatom.WINDOW)
        items = []
        for xid in reversed(clients.value if clients else []):
            if focused and selected != xid:
                continue
            try:
                window = connection.create_resource_object("window", xid)
                info = window.get_attributes()
                if info.map_state != X.IsViewable or info.override_redirect:
                    continue
                owner = window.get_full_property(connection.intern_atom("_NET_WM_PID"), Xatom.CARDINAL)
                pid = int(owner.value[0]) if owner and len(owner.value) else 0
                title = window.get_full_property(connection.intern_atom("_NET_WM_NAME"), X.AnyPropertyType)
                name = title.value.decode(errors="replace") if title else window.get_wm_name()
                if not name or name == "BlitzRecorder" or pid == os.getpid():
                    continue
                geometry = window.get_geometry()
                if geometry.width < 16 or geometry.height < 16:
                    continue
                kind = window.get_full_property(connection.intern_atom("_NET_WM_WINDOW_TYPE"), Xatom.ATOM)
                regular = not kind or connection.intern_atom("_NET_WM_WINDOW_TYPE_NORMAL") in kind.value
                if focused and (not regular or geometry.width < 160 or geometry.height < 90):
                    continue
                items.append(
                    dict(
                        id=f"window:{xid}",
                        label=name,
                        width=geometry.width,
                        height=geometry.height,
                        owner=str(pid),
                        isWindow=True,
                    )
                )
            except Exception:
                continue
        return items
    finally:
        connection.close()


def screens():
    if os.environ.get("XDG_SESSION_TYPE") == "wayland" or (not x11() and os.environ.get("WAYLAND_DISPLAY")):
        return [dict(id="portal", label="Choose screen or window…")]
    if not x11():
        return []
    items = [dict(id="desktop", label="Entire desktop")]
    monitors = query(["xrandr", "--listmonitors"])
    for name, w, h, x, y in re.findall(r"\d+: [*+]*(\S+) (\d+)/\d+x(\d+)/\d+\+(\d+)\+(\d+)", monitors):
        items.append(
            dict(
                id=f"display:{name}", label=f"{name} · {w} × {h}", width=int(w), height=int(h), x=int(x), y=int(y)
            )
        )
    try:
        from Xlib import display

        connection = display.Display()
    except Exception:
        return items
    try:
        items[0].update(width=connection.screen().width_in_pixels, height=connection.screen().height_in_pixels)
        if len(items) == 2 and items[1]["width"] == items[0]["width"] and items[1]["height"] == items[0]["height"]:
            items.pop()
        items.extend(window_catalog())
    finally:
        connection.close()
    return items


def cameras_available():
    cameras = []
    for node in sorted(Path("/sys/class/video4linux").glob("video*")):
        if (node / "index").read_text().strip() == "0":
            cameras.append(dict(id=f"/dev/{node.name}", label=(node / "name").read_text().strip()))
    return cameras


def devices():
    cameras = cameras_available()
    audio = {"mic": [], "systemAudio": []}
    try:
        sources = json.loads(query(["pactl", "--format=json", "list", "sources"]) or "[]")
    except json.JSONDecodeError:
        sources = []
    defaults = [query(["pactl", "get-default-source"]), query(["pactl", "get-default-sink"]) + ".monitor"]
    for entry in sources:
        name = entry["name"]
        key = "systemAudio" if name.endswith(".monitor") else "mic"
        audio[key].insert(
            0 if name in defaults else len(audio[key]),
            dict(id=name, label=entry.get("description", name).removeprefix("Monitor of ")),
        )
    return dict(screen=screens(), camera=cameras, **audio)


def selected_area(source, *, region):
    if not region:
        return source
    if not source or not all(
        type(region.get(key)) is int for key in ("x", "y", "width", "height", "sourceWidth", "sourceHeight")
    ):
        raise ValueError("Select the recording area again.")
    if region["sourceWidth"] != source.get("width") or region["sourceHeight"] != source.get("height"):
        raise ValueError("The size of the source changed. Select the recording area again.")
    x, y, width, height = (region[key] for key in ("x", "y", "width", "height"))
    if not (
        x >= 0
        and y >= 0
        and width >= 16
        and height >= 16
        and x + width <= source["width"]
        and y + height <= source["height"]
        and not (x | y | width | height) & 1
    ):
        raise ValueError("Choose an area inside this screen or window.")
    return dict(source, x=source.get("x", 0) + x, y=source.get("y", 0) + y, width=width, height=height)


def portal_crop(*, region, size):
    if not region:
        return ""
    if not size:
        raise ValueError("The desktop did not report the size of the selected window.")
    area = selected_area(dict(width=size[0], height=size[1]), region=region)
    return (
        f"crop=w=2*trunc(iw*{area['width']}/{size[0]}/2):h=2*trunc(ih*{area['height']}/{size[1]}/2)"
        f":x=2*trunc(iw*{area['x']}/{size[0]}/2):y=2*trunc(ih*{area['y']}/{size[1]}/2):exact=1,"
    )


def composite_source(*, window, area, fps, preview):
    w, h = area["width"], area["height"]
    scale = min(1, 1280 / max(w, h)) if preview else 1
    width, height = [max(2, 2 * round(v * scale / 2)) for v in (w, h)] if preview else (w, h)
    folder = Path(__file__).resolve().parent
    helper = folder / "preview"
    if not helper.is_file():
        helper = folder / ".build/BlitzRecorder-Linux/preview"
    source = [helper, *map(str, (window, area.get("x", 0), area.get("y", 0), w, h, width, height, fps))]
    options = [
        "-f",
        "rawvideo",
        "-pixel_format",
        "bgr0",
        "-video_size",
        f"{width}x{height}",
        "-framerate",
        str(fps),
    ]
    if not preview:
        options += ["-use_wallclock_as_timestamps", "1"]
    return source, options


def isolated_window(*, target, area, fps, preview):
    if not re.fullmatch(r"window:[1-9]\d*", target or ""):
        raise ValueError("Select an app window.")
    prefix = "view" if preview else "watch"
    return composite_source(window=f"{prefix}:{target.split(':')[1]}", area=area, fps=fps, preview=preview)


def phone_camera(device):
    if not isinstance(device, str) or not re.fullmatch(r"iphone:[0-9a-f]{32}", device):
        return None
    directory = Path("/dev/shm") / ("blitzrecorder-" + device[7:])
    path = directory / "monitor.jpg"
    if (
        directory.is_symlink()
        or not directory.is_dir()
        or directory.stat().st_uid != os.getuid()
        or path.is_symlink()
        or not path.is_file()
        or time.time() - path.stat().st_mtime > 15
    ):
        raise ValueError("Reconnect the iPhone and wait for its live preview.")
    return path


def camera_format(request, *, preview):
    camera = request.get("camera")
    if not camera:
        return None
    device = "/dev/video0" if camera is True else camera
    if path := phone_camera(device):
        raw = query(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", path])
        if not re.fullmatch(r"\d{1,4},\d{1,4}", raw):
            raise ValueError("Wait for the iPhone preview before recording.")
        width, height = map(int, raw.split(","))
        if not 2 <= width <= 2048 or not 2 <= height <= 2048:
            raise ValueError("Unexpected iPhone preview size.")
        return dict(width=width, height=height, options=[], bitrate=6000000)
    if not re.fullmatch(r"/dev/video\d+", device):
        raise ValueError("Select an available camera.")
    parts = query(
        [Path(__file__).with_name("camera-mode"), device, str(request.get("fps", 30)), str(int(preview))]
    ).split()
    if len(parts) != 6:
        return None
    pixel = parts[0]
    width, height, num, den, bitrate = map(int, parts[1:])
    options = ["-input_format", pixel, "-video_size", f"{width}x{height}"]
    if num and den:
        options += ["-framerate", f"{num}/{den}"]
    return dict(width=width, height=height, options=options, bitrate=bitrate)


def camera_controls(request):
    device = request.get("deviceId")
    if (
        not isinstance(device, str)
        or not re.fullmatch(r"/dev/video\d+", device)
        or not any(item["id"] == device for item in cameras_available())
    ):
        raise ValueError("Select an available camera.")
    command = [Path(__file__).with_name("camera-mode"), device, "--controls"]
    if "key" in request or "value" in request:
        key, value = request.get("key"), request.get("value")
        if not isinstance(key, str) or not re.fullmatch(r"[a-zA-Z]+", key) or type(value) is not int:
            raise ValueError("Invalid camera setting.")
        command += [key, str(value)]
    raw = query(command)
    if not raw:
        raise ValueError("Cannot access the camera settings. Check the connection and try again.")
    mode = camera_format(dict(camera=device, fps=request.get("fps", 30)), preview=False) or {}
    return dict(controls=json.loads(raw), width=mode.get("width", 0), height=mode.get("height", 0))


def camera_devices(request):
    main = request.get("camera")
    extra = request.get("extraCameraIds") or []
    if not isinstance(extra, list) or (extra and not main):
        raise ValueError("Choose a primary camera before adding an angle.")
    if not main:
        return {}
    devices = ["/dev/video0" if main is True else main, *extra]
    if not all(
        isinstance(item, str) and (re.fullmatch(r"/dev/video\d+", item) or phone_camera(item)) for item in devices
    ):
        raise ValueError("Select an available camera.")
    if len(set(devices)) != len(devices):
        raise ValueError("Choose a different camera for each angle.")
    return {"camera.mp4" if i == 1 else f"camera-{i}.mp4": item for i, item in enumerate(devices, 1)}


def source_args(request, *, pipe=None, separate_cursor=False, camera_modes=None):
    fps = request.get("fps", 30)
    if fps not in (24, 30, 60):
        raise ValueError("Unsupported recording frame rate")
    inputs = {}
    if pipe is not None:
        inputs["screen.mp4"] = ["-f", "yuv4mpegpipe", "-i", f"pipe:{pipe}"]
    elif target := request.get("screen", "desktop"):
        display = os.environ.get("DISPLAY")
        if not x11():
            raise RuntimeError("Choose an X11 session to record your desktop.")
        source = next((item for item in screens() if item["id"] == target), None)
        if not source:
            raise ValueError("Select an available screen or window.")
        source = selected_area(source, region=request.get("region"))
        options = ["-f", "x11grab", "-framerate", str(fps)]
        if separate_cursor:
            options += ["-draw_mouse", "0"]
        if target.startswith("window:"):
            options += ["-window_id", target.split(":")[1]]
        if target.startswith("display:") or request.get("region"):
            options += ["-video_size", f"{source['width']}x{source['height']}"]
            display += f"+{source['x']},{source['y']}"
        inputs["screen.mp4"] = [*options, "-i", display]
    for name, device in camera_devices(request).items():
        if path := phone_camera(device):
            inputs[name] = [
                "-re",
                "-f",
                "image2",
                "-pattern_type",
                "none",
                "-loop",
                "1",
                "-framerate",
                str(fps),
                "-i",
                str(path),
            ]
            continue
        mode = (camera_modes or {}).get(name)
        options = mode["options"] if mode else []
        inputs[name] = ["-f", "v4l2", *options, "-i", device]
    if not inputs:
        raise ValueError("Choose a screen or camera to record.")

    def read_audio(name):
        return [
            "parec",
            "--raw",
            "--latency-msec=30",
            "--process-time-msec=10",
            "--rate=48000",
            "--channels=2",
            "--format=s16le",
            "--client-name=BlitzRecorder",
            "--device",
            name if name != "default" else "@DEFAULT_SOURCE@",
        ]

    extra_mics = request.get("extraMicrophoneIds") or []
    if not isinstance(extra_mics, list) or not all(isinstance(item, str) and item for item in extra_mics):
        raise ValueError("Choose a microphone for each track.")
    if extra_mics and (not request.get("mic") or len(set([request["mic"], *extra_mics])) != len(extra_mics) + 1):
        raise ValueError("Choose a different microphone for each track.")
    for key, filename in (("mic", "audio.m4a"), ("systemAudio", "system-audio.m4a")):
        if name := request.get(key):
            if name is True:
                name = "default" if key == "mic" else query(["pactl", "get-default-sink"]) + ".monitor"
            if key == "mic" and extra_mics:
                for index, device in enumerate([name, *extra_mics], 1):
                    inputs[f"microphone-{index}.m4a"] = read_audio(device)
                continue
            inputs[filename] = read_audio(name)
    return inputs


class CursorTrack:
    def __init__(self, target, *, region=None):
        self.done = threading.Event()
        self.samples = []
        self.target = target
        self.region = region
        self.source = next((s for s in screens() if s["id"] == target), None)
        self.source = selected_area(self.source, region=region)
        self.available = bool(self.source and self.source.get("width"))
        self.worker = threading.Thread(target=self.sample, daemon=True)

    def start(self, started, *, directory):
        self.started = started
        self.directory = directory
        self.worker.start()

    def sample(self):
        if not self.available:
            return
        from Xlib import X, display

        connection = display.Display()
        try:
            target = self.source
            window = connection.screen().root
            current = None
            window_source = self.target.startswith("window:")
            pressed = False
            last = None
            idle = None
            checkpoint = 0
            next_flush = 1
            while not self.done.is_set():
                try:
                    if window_source and current != self.target:
                        current = self.target
                        window = connection.create_resource_object("window", int(current.split(":")[1]))
                        last = None
                    point = window.query_pointer()
                    if window_source and not self.region:
                        size = window.get_geometry()
                        scale = min(target["width"] / size.width, target["height"] / size.height)
                        x = 0.5 + (point.win_x - size.width / 2) * scale / target["width"]
                        y = 0.5 + (point.win_y - size.height / 2) * scale / target["height"]
                        visible = 0 <= point.win_x < size.width and 0 <= point.win_y < size.height
                    else:
                        x = (point.win_x - target.get("x", 0)) / target["width"]
                        y = (point.win_y - target.get("y", 0)) / target["height"]
                        visible = 0 <= x <= 1 and 0 <= y <= 1
                    down = bool(point.mask & (X.Button1Mask | X.Button3Mask))
                except Exception:
                    x, y, down, visible = 0, 0, False, False
                now = time.monotonic() - self.started
                clicked = visible and down and not pressed
                if last != (x, y, visible) or clicked:
                    if idle:
                        self.samples.append(idle)
                        idle = None
                    last = (x, y, visible)
                    self.samples.append(dict(time=now, x=x, y=y, visible=visible, clicked=clicked, rendered=True))
                else:
                    idle = dict(self.samples[-1], time=now, clicked=False)
                pressed = down
                if now >= next_flush and len(self.samples) > checkpoint:
                    from recording_journal import CURSOR

                    try:
                        with (self.directory / CURSOR).open("a") as log:
                            log.write(json.dumps(self.samples[checkpoint:]) + "\n")
                        checkpoint = len(self.samples)
                        next_flush = now + 1
                    except OSError:
                        next_flush = now + 10
                self.done.wait(1 / 60)
        finally:
            connection.close()

    def finish(self, directory):
        self.done.set()
        self.worker.join(timeout=1)
        if self.samples:
            from recording_journal import CURSOR, store

            store(path=directory / "cursor-track.json", value=dict(version=2, samples=self.samples))
            (directory / CURSOR).unlink(missing_ok=True)


class RecordingShortcuts:
    def __init__(self, send):
        self.ready = threading.Event()
        self.done = threading.Event()
        self.thread = threading.Thread(target=self.listen, args=(send,), daemon=True)
        self.thread.start()

    def listen(self, send):
        from select import select

        try:
            from Xlib import XK, X, display

            connection = display.Display()
        except Exception:
            return
        try:
            root = connection.screen().root
            actions = {}
            for key, modifier, action in (("r", X.ShiftMask, "stopShortcut"), ("h", X.Mod1Mask, "toggleControls")):
                code = connection.keysym_to_keycode(XK.string_to_keysym(key))
                if not code:
                    continue
                actions[code] = action
                for extra in (0, X.LockMask, X.Mod2Mask, X.LockMask | X.Mod2Mask):
                    root.grab_key(code, X.ControlMask | modifier | extra, False, X.GrabModeAsync, X.GrabModeAsync)
            connection.sync()
            self.ready.set()
            last = 0
            while not self.done.is_set():
                if not connection.pending_events() and not select([connection], [], [], 0.25)[0]:
                    continue
                event = connection.next_event()
                if event.type != X.KeyPress or event.detail not in actions:
                    continue
                action = actions[event.detail]
                now = time.monotonic()
                if action == "stopShortcut" or now - last > 0.3:
                    send(dict(event=action))
                last = now
                if action == "stopShortcut":
                    return
        finally:
            connection.close()

    def close(self):
        self.done.set()
        self.thread.join(timeout=1)
