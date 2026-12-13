#!/usr/bin/python3
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cursor
import library
from media import FFMPEG, Capture, export, frames, levels, prepare_filters, probe, render_args, run
from portal import PortalShortcuts, ScreenCast, WaylandControls
from recording_journal import RecordingJournal
from recovery import recover_recordings
from sources import (
    RecordingShortcuts,
    camera_controls,
    camera_devices,
    camera_format,
    composite_source,
    devices,
    isolated_window,
    portal_crop,
    selected_area,
    source_args,
    x11,
)

HERE = Path(__file__).resolve().parent
BRIDGE = HERE / "StudioBridgeCLI"
UI = HERE / "ui/index.html"
if not UI.exists():
    UI = HERE.parent / "Desktop/ui/index.html"
if not BRIDGE.exists():
    BRIDGE = HERE / ".build/debug/StudioBridgeCLI"


def whisper_binary():
    executable = HERE / "whisper/whisper-cli"
    fast = executable.parent / "avx2/whisper-cli"
    if fast.is_file():
        try:
            flags = [
                set(line.split(":", 1)[1].split())
                for line in Path("/proc/cpuinfo").read_text().splitlines()
                if line.startswith("flags") and ":" in line
            ]
            if flags and all({"avx2", "fma", "f16c", "sse4_2"}.issubset(features) for features in flags):
                return str(fast)
        except OSError:
            pass
    return str(executable) if executable.is_file() else shutil.which("whisper-cli")


class Studio:
    def __init__(self, *, root, send, smoke=False):
        root.mkdir(parents=True, exist_ok=True)
        self.root = root.resolve()
        self.additional_roots = ()
        self.export_folder = None
        self.last_export = None
        self.agent_render = is_agent_render(self.root)
        self.send = send
        self.smoke = smoke
        self.capture = self.stream = self.take = None
        self.style = {}
        self.voice = None
        self.inputs = {}
        self.preview_source = None
        self.window_id = None
        self.portal = None
        self.shortcut = None
        self.hide_for_snapshot = None
        self.hide_for_recording = None
        self.show_after_recording = None
        self.scratch = tempfile.TemporaryDirectory(prefix="blitzrecorder-", dir="/tmp")
        self.screen_photo = Path(self.scratch.name) / "selected-screen.jpg"
        self.last_live_audio = None
        self.cursor_points = []
        self.cursor_settings = None
        self.playing = False
        self.speed = 1.0
        self.monitor = 1.0
        self.have_speakers = None
        self.position = 0
        self.bridge = subprocess.Popen([BRIDGE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def engine(self, **request):
        self.bridge.stdin.write(json.dumps(request) + "\n")
        self.bridge.stdin.flush()
        reply = json.loads(self.bridge.stdout.readline())
        if not reply["ok"]:
            raise RuntimeError(reply["error"])
        return reply["payload"]

    def directory(self, path):
        target = Path(path).resolve()
        libraries = (self.root, *self.additional_roots)
        if not target.is_dir() or not any(target.is_relative_to(root) for root in libraries):
            raise ValueError("Choose a recording in the recording library.")
        return target

    def locations(self, request):
        result = self.engine(command="desktopLocations", root=str(self.root), **request)
        self.additional_roots = tuple(
            Path(item["folder"]) for item in result["locations"] if item["connected"] and not item["primary"]
        )
        return result

    def copy_export(self, request):
        folder = self.export_folder
        source = self.last_export
        layout = request["layout"]
        if not folder or Path(request["folder"]) != folder or folder.resolve() != folder:
            raise ValueError("Choose the export folder again.")
        if (
            layout not in ("Landscape", "Vertical", "Square")
            or not source
            or source.is_symlink()
            or not source.is_file()
        ):
            raise ValueError("Export a video before saving a copy.")
        name = f"BlitzRecorder - {layout}"
        for index in range(1, 10001):
            suffix = "" if index == 1 else f" ({index})"
            destination = folder / f"{name}{suffix}{source.suffix}"
            try:
                with destination.open("xb") as target:
                    try:
                        with source.open("rb") as stream:
                            shutil.copyfileobj(stream, target, 1024 * 1024)
                        target.flush()
                        os.fsync(target.fileno())
                    except OSError:
                        destination.unlink(missing_ok=True)
                        raise
                return dict(path=str(destination))
            except FileExistsError:
                continue
        raise ValueError("Choose another folder to save this video.")

    def speech_input(self, request):
        path = self.directory(request["directory"])
        if self.take and path.samefile(self.take["directory"]):
            take = self.take
            duration = self.timeline["takeDuration"]
        elif request.get("automatic") and path.parent == self.root.resolve() and path.name.startswith("take-"):
            take = self.engine(command="openTake", directory=str(path))["take"]
            duration = float(request["duration"])
        else:
            raise ValueError("Select the recording to transcribe.")
        microphone = take.get("microphonePath")
        system = take.get("systemAudioPath")
        source = request.get("audioSource", "auto")
        tracks = {
            key: value
            for key, value in (("microphone", microphone), ("systemAudio", system))
            if value and source in ("auto", key)
        }
        if not tracks:
            raise ValueError("This recording has no audio for the selected source. Change the source in Settings.")
        if any(Path(track).resolve().parent != path or Path(track).is_symlink() for track in tracks.values()):
            raise ValueError("Keep the audio inside the original recording.")
        return dict(directory=str(path), duration=duration, tracks=tracks)

    def transcribe(self, *, request, worker):
        model = Path(os.environ.get("WHISPER_MODEL") or HERE / "models/ggml-base.bin")
        if request.get("modelPath"):
            selected = Path(request["modelPath"])
            data = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")
            choices = {"ggml-medium-q5_0.bin", "ggml-large-v3-turbo-q5_0.bin", "ggml-large-v3-q5_0.bin"}
            if (
                selected.name not in choices
                or selected.is_symlink()
                or selected.resolve().parent != (data / "BlitzRecorder/Speech").resolve()
            ):
                raise ValueError("Choose a downloaded speech model in Settings.")
            model = selected
        detector = HERE / "models/ggml-silero-v6.2.0.bin"
        cli = whisper_binary()
        if not cli or not model.is_file() or not detector.is_file():
            raise ValueError("Local transcription files are missing. Reinstall BlitzRecorder to restore them.")
        language = request.get("language", "auto")
        if language != "auto" and not (
            2 <= len(language) <= 3 and language.isascii() and language.isalpha() and language.islower()
        ):
            raise ValueError("Choose a supported transcription language.")
        if model.name.endswith(".en.bin"):
            language = "en"
        source = worker.submit(self.speech_input, request).result()
        prompt = request.get("prompt", "")
        if not isinstance(prompt, str) or len(prompt) > 4000:
            raise ValueError("Shorten the vocabulary in Settings.")
        with tempfile.TemporaryDirectory() as tmp:
            results = []
            for key, path in source["tracks"].items():
                wav = str(Path(tmp) / (key + ".wav"))
                run(FFMPEG + ["-i", path, "-ar", "16000", "-ac", "1", wav])
                args = [
                    cli,
                    "-m",
                    model,
                    "-f",
                    wav,
                    "-l",
                    language,
                    "-ojf",
                    "-of",
                    wav,
                    "-np",
                    "--vad",
                    "-vm",
                    detector,
                    "-vt",
                    "0.35",
                    "-vp",
                    "180",
                ]
                if prompt:
                    args.extend(["--prompt", prompt])
                run(args, timeout=max(600, source["duration"] * 4))
                voices = wav + ".json.voices"
                run(
                    [HERE / "Portrait/speaker", wav, wav + ".json.vad", voices, HERE / "Portrait/wespeaker.onnx"],
                    timeout=max(600, source["duration"] * 4),
                )
                results.append(
                    dict(audioSource=key, whisperJsonPath=wav + ".json", audioPath=wav, voicePath=voices)
                )
            return worker.submit(
                self.engine,
                command="importWhisperJson",
                directory=source["directory"],
                whisperSources=results,
                speakerCount=request.get("speakerCount", "automatic"),
                duration=source["duration"],
            ).result()

    def stop_stream(self):
        process, self.stream = self.stream, None
        if process and process.poll() is None:
            process.kill()
            process.wait()

        if self.preview_source:
            self.preview_source.kill()
            self.preview_source.wait()
            self.preview_source = None

    def stream_frames(self, *, args, playback, still=False, source=None, monitor=False):
        self.stop_stream()
        prepare_filters(args=args, folder=self.scratch.name)
        if source:
            self.preview_source = (
                source
                if isinstance(source, subprocess.Popen)
                else subprocess.Popen(source, stdout=subprocess.PIPE)
            )
        pipe = self.preview_source.stdout if self.preview_source else None
        try:
            process = subprocess.Popen(args, stdin=pipe, stdout=subprocess.PIPE)
        finally:
            if pipe:
                pipe.close()
        self.stream = process
        start = self.position
        ranges = self.timeline["removedRanges"] if playback and not still else []

        def consume():
            count = 0
            for image in frames(process):
                if self.stream is not process:
                    process.stdout.close()
                    return
                if playback:
                    time = start + count / 15
                    for cut in ranges:
                        if time >= cut["start"] and start < cut["end"]:
                            time += cut["end"] - max(start, cut["start"])
                    self.position = time
                self.send(
                    dict(
                        event="frame",
                        mode="recording" if monitor else "playback" if playback else "preview",
                        timeSec=self.position,
                        dataUrl=image,
                    )
                )
                count += 1
            process.stdout.close()
            status = process.wait()
            if self.stream is process:
                if monitor and (status or not count):
                    self.send(dict(event="monitorFailed"))
                elif status or not count:
                    self.send(
                        dict(event="mediaError", error="Cannot display frames. Check video and audio devices.")
                    )
                if playback and not still:
                    self.playing = False
                    self.position = 0
                    self.send(dict(event="playbackState", playing=False, ended=not status))

        threading.Thread(target=consume, daemon=True).start()

    def monitor_options(self, request):
        speed = float(request.get("speed", 1))
        volume = float(request.get("monitor", 1))
        if speed not in (0.5, 0.75, 1, 1.25, 1.5, 2, 2.5) or not 0 <= volume <= 1:
            raise ValueError("Invalid playback settings.")
        self.speed, self.monitor = speed, volume

    def prepare_voice(self, request):
        voice = self.voice
        if not voice or voice.directory != request.get("directory"):
            raise ValueError("Open a recording with a microphone first.")

        def progress(value):
            if voice is not self.voice:
                return False
            self.send(dict(event="voiceProgress", job=request.get("job"), value=value))
            return True

        return voice.prepare(request=request, progress=progress)

    def show(self):
        if (
            self.playing
            and self.monitor
            and (self.audio or self.style.get("musicPath"))
            and self.have_speakers is None
        ):
            try:
                reply = subprocess.run(
                    ["pactl", "info"], timeout=2, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
                )
                self.have_speakers = reply.returncode == 0
            except (OSError, subprocess.TimeoutExpired):
                self.have_speakers = False
            if not self.have_speakers:
                self.send(dict(event="notice", text="No sound output available. Playing video only."))
        args = render_args(
            take=self.voice.use(take=self.take, token=self.voice.preview)
            if self.voice and self.playing
            else self.take,
            style=self.style,
            timeline=self.timeline,
            preview=True,
            start=self.position,
            still=not self.playing,
            speed=self.speed,
            monitor=self.monitor if self.have_speakers else 0,
        )
        self.stream_frames(args=args, playback=True, still=not self.playing)

    def reload(self, path):
        self.take = self.engine(command="openTake", directory=str(path))["take"]
        library.add_camera_angles(self.take)
        video = self.take.get("screenPath") or self.take.get("cameraPath")
        if not video:
            raise ValueError("Recording has no video")
        duration = float(probe(Path(video))["format"]["duration"])
        self.timeline = self.engine(command="computeTimeMap", duration=duration, cuts=self.take["cuts"])
        self.audio = self.take.get("microphonePath") or self.take.get("systemAudioPath")

    def compose(self, request, *, exporting=False):
        if "scene" not in request:
            return request
        extras = request.get("extras", {})
        style = self.engine(
            command="resolveDesktopScene",
            directory=request.get("directory"),
            scene=request["scene"],
            extras=extras,
            zoomEvents=request.get("zoomEvents", []),
            inputs=self.inputs,
            exporting=exporting,
            editedDuration=self.timeline["editedDuration"] if exporting else 0,
        )
        if (
            self.take
            and self.cursor_points
            and "screen" in self.inputs
            and extras.get("cursor", {}).get("visible", True)
        ):
            path = Path(self.scratch.name) / "motion.ass"
            preferences = extras.get("cursor", {})
            if self.cursor_settings != preferences:
                script = cursor.cursor_script(
                    points=self.cursor_points, source=self.inputs["screen"], settings=preferences
                )
                staging = path.with_suffix(".tmp")
                staging.write_text(script)
                staging.replace(path)
                self.cursor_settings = preferences.copy()
            style["cursorOverlay"] = path
        return style

    def snapshot_input(self):
        if not self.screen_photo.is_file():
            restore = self.hide_for_snapshot() if self.hide_for_snapshot else None
            try:
                self.portal.snapshot(self.screen_photo)
            except Exception:
                self.screen_photo.unlink(missing_ok=True)
                raise
            finally:
                if restore:
                    restore()
        return [
            "-re",
            "-f",
            "image2",
            "-framerate",
            "12",
            "-loop",
            "1",
            "-pattern_type",
            "none",
            "-i",
            str(self.screen_photo),
        ]

    def hide_display_controls(self, request):
        if (
            self.portal
            and not self.portal.window
            and not request.get("includesRecorderUI")
            and self.hide_for_recording
        ):
            self.show_after_recording = self.hide_for_recording()

    def restore_display_controls(self):
        recovery, self.show_after_recording = self.show_after_recording, None
        if recovery:
            recovery()

    def close_portal(self):
        self.restore_display_controls()
        self.screen_photo.unlink(missing_ok=True)
        if self.portal:
            self.portal.close()
            self.portal = None

    def release_shortcuts(self):
        if self.shortcut:
            self.shortcut.close()
            self.shortcut = None

    def finish(self):
        self.release_shortcuts()
        self.stop_stream()
        capture, self.capture = self.capture, None
        if not capture:
            raise ValueError("No recording in progress.")
        finished = False
        try:
            capture.finish()
            self.last_live_audio = capture.audio.live if capture.audio else None
            self.write_project(
                directory=capture.directory,
                scene=capture.request.get("scene"),
                extras=capture.request.get("extras", {}),
            )
            finished = True
            return {"takeDir": str(capture.directory)}
        finally:
            self.close_portal()
            if capture.journal:
                capture.journal.close(finished=finished)

    def write_project(self, *, directory, scene, extras):
        if (directory / "screen.mp4").exists():
            run([BRIDGE, "--finalize", directory])
        else:
            library.create_manifest(directory)
        if scene:
            self.engine(command="saveDesktopEdit", directory=str(directory), scene=scene, cuts=[], extras=extras)

    def write_recovered(self, *, directory, scene, extras):
        self.write_project(directory=directory, scene=scene, extras=extras)
        self.engine(command="renameRecording", directory=str(directory), title="Recovered recording")

    def close(self):
        self.release_shortcuts()
        self.stop_stream()
        try:
            if self.capture:
                self.finish()
        finally:
            self.close_portal()
            try:
                self.bridge.stdin.close()
            except BrokenPipeError:
                pass
            self.bridge.wait()
            self.bridge.stdout.close()
            self.scratch.cleanup()

    def handle(self, request):
        cmd = request.get("nativeCommand")
        if "directory" in request:
            request["directory"] = str(self.directory(request["directory"]))
        if not cmd:
            if request["command"] == "desktopLocations":
                if (
                    self.capture
                    or self.agent_render
                    or request.get("action") not in ("review", "include", "remove")
                ):
                    raise ValueError("Choose a library folder from Settings.")
                return self.locations(
                    dict(
                        action=request["action"],
                        folder=request.get("folder", ""),
                        brief=bool(request.get("brief")),
                    )
                )
            if request["command"] == "libraryTrash" and self.capture:
                raise ValueError("Stop recording before changing the library.")
            if request["command"] in ("listTakes", "desktopLibrary", "libraryTrash"):
                request["root"] = str(self.root)
            if request["command"] == "importWhisperJson":
                raise ValueError("Use local transcription")
            return self.engine(**request)
        if cmd == "recoverRecordings":
            return recover_recordings(root=self.root, finalize=self.write_recovered)
        if cmd == "getInit":
            if self.agent_render:
                (self.root / "render-started").write_text("ready")
            return dict(
                agentRender=self.agent_render,
                outputRoot=str(self.root),
                agentExecutable=str(BRIDGE.resolve()),
                devices={} if self.agent_render else devices(),
                floatingControls=bool(self.window_id),
                canStopGlobally=bool(x11() and self.window_id),
                waylandControls=bool(self.hide_for_recording),
                shortcutPortal=not self.smoke
                and not self.agent_render
                and not x11()
                and PortalShortcuts.available(),
                smoke=self.smoke,
                phoneTestPort=int(os.environ.get("BR_PHONE_TEST_PORT", "0")) if self.smoke else 0,
                portraitTest=self.smoke and (self.root / "checks/portrait/camera.mp4").is_file(),
                recoveryTest=self.smoke and os.environ.get("BR_RECOVERY_CHECK") == "1",
                privateDisplay=self.smoke and os.environ.get("BR_XVFB_TEST") == "1",
                windowPair=self.smoke and os.environ.get("BR_WINDOW_PAIR") == "1",
            )
        if cmd == "liveScreen":
            return self.capture.live_screen() if self.capture else {}
        if cmd == "liveAudio":
            if self.capture:
                tap = self.capture.audio.live if self.capture.audio else None
            else:
                tap, self.last_live_audio = self.last_live_audio, None
            packets = tap.drain() if tap else []
            return self.engine(command="liveNotes", action="ingest", audio=packets) if packets else {}
        if cmd == "cameraControls":
            if self.capture or self.smoke:
                raise ValueError("Camera settings are unavailable during recording or tests.")
            return camera_controls(request)
        if cmd == "devices":
            return devices()
        if cmd == "metadata":
            return self.engine(command="desktopMetadata", directory=request["directory"])
        if cmd == "audioLevels":
            directory = Path(request["directory"])
            audio = next(
                (
                    file
                    for name in ("audio.m4a", "system-audio.m4a")
                    if (file := directory / name).is_file() and file.resolve().is_relative_to(directory)
                ),
                None,
            )
            if request.get("source") == "systemAudio":
                selected = directory / "system-audio.m4a"
                audio = selected if selected.is_file() and selected.resolve().is_relative_to(directory) else None
            elif token := request.get("voiceToken"):
                voice, take = self.voice, self.take
                if not voice or not take or voice.directory != str(directory):
                    raise ValueError("Reopen the recording to analyze the processed microphone.")
                audio = Path(voice.use(take=take, token=token)["microphonePath"])
            return dict(rmsDb=levels(audio))
        if cmd == "sourceFrame":
            take = self.take
            folder = Path(request["directory"])
            track = request["track"]
            if not take or not folder.samefile(take["directory"]) or track not in self.inputs:
                raise ValueError("Open a recording to view its sources.")
            if track not in ("screen", "camera") and not (
                track.startswith("camera-") and track[7:].isdigit() and len(track) <= 12
            ):
                raise ValueError("Choose a video source.")
            path = Path(take[track + "Path"])
            if not path.is_file() or path.is_symlink() or path.resolve().parent != folder.resolve():
                raise ValueError("Video source unavailable.")
            return library.source_frame(path=path, time=float(request["timeSec"]))
        if cmd == "thumbnail":
            directory = Path(request["directory"])
            track = request.get("track")
            names = ["screen", "camera"]
            if track == "camera" or (
                isinstance(track, str) and track.startswith("camera-") and track[7:].isdigit() and len(track) <= 12
            ):
                names = [track]
            path = next(
                (
                    p
                    for name in names
                    for ext in (".mp4", ".mov")
                    if (p := directory / (name + ext)).is_file() and p.resolve().is_relative_to(directory)
                ),
                None,
            )
            return library.thumbnail(path, filmstrip=bool(request.get("track")))
        if cmd == "rename":
            return self.engine(command="renameRecording", directory=request["directory"], title=request["title"])
        elif cmd == "saveEdit":
            if not self.take or self.take["directory"] != request["directory"]:
                raise ValueError("Open the recording before editing.")
            result = self.engine(
                command="saveDesktopEdit",
                directory=request["directory"],
                baseRevision=request.get("baseRevision"),
                scene=request["scene"],
                userEdit=True,
                cuts=request["cuts"],
                captions=request["captions"],
                zoomEvents=request.get("zoomEvents", []),
                extras=request["extras"],
            )
            self.style = self.compose(request)
            self.timeline = self.engine(
                command="computeTimeMap", duration=self.timeline["takeDuration"], cuts=request["cuts"]
            )
            self.show()
            return {**self.timeline, "editRevision": result.get("editRevision")}
        elif cmd == "setSceneStyle":
            self.style = self.compose(request)
            if self.take:
                self.show()
        elif cmd == "portalShortcuts":
            if self.capture or self.agent_render or x11() or self.smoke:
                raise ValueError("Desktop shortcut configuration is unavailable.")
            self.release_shortcuts()
            if not request.get("enable"):
                return {}
            binding = PortalShortcuts(send=lambda data: self.send(data) if self.capture else None)
            if request.get("arm"):
                self.shortcut = binding
            else:
                binding.close()
            return dict(shortcuts=binding.keys)
        elif cmd == "portalScreen":
            if self.capture or self.agent_render or x11():
                raise ValueError("Choose a screen before recording.")
            self.stop_stream()
            if not request.get("refresh") or not self.portal:
                choice = ScreenCast()
                self.close_portal()
                self.portal = choice
            self.screen_photo.unlink(missing_ok=True)
            return dict(window=self.portal.window, size=self.portal.size)
        elif cmd == "portalSize":
            if self.capture:
                raise RuntimeError("Already recording")
            if not self.portal:
                self.portal = ScreenCast()
            if not self.portal.size:
                raise ValueError("This desktop does not report a screen size. Select a whole window instead.")
            return dict(width=self.portal.size[0], height=self.portal.size[1])
        elif cmd == "startPreview":
            if self.capture:
                raise RuntimeError("Already recording")
            self.stop_stream()
            wayland = request.get("screen") == "portal"
            if wayland and not self.portal:
                self.portal = ScreenCast()
            if not wayland:
                self.close_portal()
            angles_by_file = camera_devices(request)
            angles = [request.get("extras", {}).get("cameraAngle", 1)]
            if request.get("scene", {}).get("secondCameraEnabled"):
                angles.append(request.get("extras", {}).get("secondCameraAngle", 2))
            names = (
                ["camera.mp4" if angle == 1 else f"camera-{angle}.mp4" for angle in angles]
                if angles_by_file
                else []
            )
            if not all(name in angles_by_file for name in names):
                raise ValueError("Select an available camera angle.")
            selected = dict(
                screen=request.get("screen", "desktop"), camera="", fps=24, region=request.get("region")
            )
            if names:
                selected["camera"] = angles_by_file[names[0]]
                selected["extraCameraIds"] = [angles_by_file[name] for name in names[1:]]
            physical = list(camera_devices(selected))
            cameras = {
                file: camera_format(dict(request, camera=angles_by_file[name]), preview=True)
                for file, name in zip(physical, names)
            }
            sources = source_args(selected, pipe=0 if wayland else None, camera_modes=cameras)
            inputs = {name: sources.pop(file) for file, name in zip(physical, names)}
            sources.update(inputs)
            display = request.get("display") or {}
            if wayland and self.portal.size:
                display = dict(width=self.portal.size[0], height=self.portal.size[1])
            display = selected_area(display, region=request.get("region"))
            self.inputs = {"screen": display}
            for file, name in zip(physical, names):
                if camera := cameras[file]:
                    self.inputs[Path(name).stem] = dict(width=camera["width"], height=camera["height"])
            source = None
            if (
                not wayland
                and "screen.mp4" in sources
                and not request.get("region")
                and (selected.get("screen") or "").startswith("window:")
            ):
                source, options = isolated_window(target=selected["screen"], area=display, fps=15, preview=True)
                sources["screen.mp4"] = [*options, "-i", "pipe:0"]
            elif (
                not wayland
                and self.window_id
                and display.get("width")
                and "screen.mp4" in sources
                and not display.get("id", "").startswith("window:")
            ):
                source, options = composite_source(window=self.window_id, area=display, fps=15, preview=True)
                sources["screen.mp4"] = [*options, "-i", "pipe:0"]
            self.style = self.compose(request)
            if wayland and request.get("region"):
                self.style["regionFilter"] = portal_crop(region=request["region"], size=self.portal.size)
            if wayland and self.style["screenEnabled"] and not self.portal.window:
                sources["screen.mp4"] = self.snapshot_input()
            args = render_args(
                take={},
                style=self.style,
                timeline=dict(takeDuration=86400, removedRanges=[]),
                preview=True,
                live=sources,
            )
            if wayland and self.style["screenEnabled"] and self.portal.window:
                source = self.portal.stream(15)
            self.stream_frames(
                args=args, playback=False, source=source if self.style.get("screenEnabled", True) else None
            )
        elif cmd == "monitorRecording":
            if not self.capture:
                return {}
            self.stop_stream()
            if not request.get("enabled") or not self.capture.part:
                return {}
            sources = self.capture.monitor_sources()
            if not sources:
                return {}
            style = self.engine(
                command="resolveDesktopScene",
                scene=request["scene"],
                extras=request["extras"],
                inputs=self.capture.part.monitor_inputs,
            )
            args = render_args(
                take={},
                style=style,
                preview=True,
                live=sources,
                start=self.capture.elapsed(),
                timeline=dict(takeDuration=86400, removedRanges=[]),
            )
            self.stream_frames(args=args, playback=False, monitor=True)
            return {}
        elif cmd == "recordingWindows":
            return {
                "windows": self.capture.windows(focused=request.get("focused") is True) if self.capture else []
            }
        elif cmd == "switchWindow":
            if not self.capture:
                raise ValueError("No recording in progress.")
            return self.capture.switch_window(request)
        elif cmd == "recordingPosition":
            if not self.capture:
                raise ValueError("No recording in progress.")
            return dict(time=self.capture.elapsed())
        elif cmd == "pauseRecording":
            if not self.capture:
                raise ValueError("No recording in progress.")
            if self.capture.part:
                self.stop_stream()
                try:
                    self.capture.pause()
                finally:
                    self.restore_display_controls()
            else:
                self.hide_display_controls(self.capture.request)
                try:
                    self.capture.resume()
                except Exception:
                    self.restore_display_controls()
                    raise
            return dict(paused=self.capture.part is None)
        elif cmd == "switchScene":
            if not self.capture:
                raise ValueError("No recording in progress.")
            elapsed = self.capture.elapsed()
            extras = self.capture.request.setdefault("extras", {})
            segments = extras.setdefault("segments", [])
            if segments and elapsed - segments[-1]["time"] < 0.05:
                segments.pop()
            section = dict(time=elapsed, layout=request["layout"])
            if request.get("transition"):
                section["transition"] = request["transition"]
            segments.append(section)
            self.capture.journal.save()
            return dict(time=elapsed)
        elif cmd == "startRecording":
            if self.capture:
                raise RuntimeError("Already recording")
            self.stop_stream()
            if request.get("screen") == "portal" and not self.portal:
                self.portal = ScreenCast()
            if request.get("screen") != "portal":
                self.close_portal()
            self.screen_photo.unlink(missing_ok=True)
            try:
                self.hide_display_controls(request)
                request["excludeWindow"] = (
                    self.window_id if x11() and not request.get("includesRecorderUI") else None
                )
                capture = Capture(root=self.root, request=request, portal=self.portal, send=self.send)
                try:
                    capture.journal = RecordingJournal(capture)
                except BaseException:
                    capture.finish()
                    raise
                self.capture = capture
                self.last_live_audio = None
            except Exception:
                self.release_shortcuts()
                self.close_portal()
                raise
            if x11() and self.window_id:
                self.shortcut = RecordingShortcuts(self.send)
            return {"takeDir": str(self.capture.directory)}
        elif cmd == "stopRecording":
            return self.finish()
        elif cmd == "closePlayback" or cmd == "stopPreview":
            self.stop_stream()
            if cmd == "closePlayback" or not request.get("keepSource"):
                self.close_portal()
            self.playing = False
            self.take = None
            self.voice = None
        elif cmd == "openTakePlayback":
            self.stop_stream()
            self.take = None
            self.position, self.playing = 0, False
            self.have_speakers = None
            self.reload(request["directory"])
            self.voice = library.VoiceFiles(self.take) if self.take.get("microphonePath") else None
            self.inputs = library.describe(self.take)
            self.cursor_points = cursor.samples(self.take["directory"])
            self.cursor_settings = None
            self.style = self.compose(request)
            self.show()
            return dict(
                durationSec=self.timeline["takeDuration"],
                peaks=[],
                hasAudio=bool(self.audio),
                inputs=self.inputs,
                hasCamera=bool(self.take.get("cameraPath")),
                hasPointer=any(p["rendered"] for p in self.cursor_points),
                hasClicks=any(p["click"] for p in self.cursor_points),
            )
        elif cmd == "copyExport":
            return self.copy_export(request)
        elif cmd == "revealInExplorer":
            folder = Path(request["path"])
            if folder != self.export_folder or folder.resolve() != folder:
                folder = self.directory(request["path"])
            if name := request.get("file"):
                asset = folder / name
                if Path(name).name != name or asset.is_symlink() or not asset.is_file():
                    raise ValueError("This recording file is unavailable.")
                from gi.repository import Gio, GLib

                try:
                    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
                    bus.call_sync(
                        "org.freedesktop.FileManager1",
                        "/org/freedesktop/FileManager1",
                        "org.freedesktop.FileManager1",
                        "ShowItems",
                        GLib.Variant("(ass)", ([asset.as_uri()], "")),
                        None,
                        Gio.DBusCallFlags.NONE,
                        1500,
                        None,
                    )
                    return {"opened": True}
                except GLib.Error:
                    pass
            subprocess.Popen(["xdg-open", folder])
            return {"opened": True}
        elif not self.take or not Path(request.get("directory", self.take["directory"])).samefile(
            self.take["directory"]
        ):
            raise ValueError("Open a recording first")
        elif cmd == "prepareVoice":
            return self.prepare_voice(request)
        elif cmd == "monitorVoice":
            if not self.voice:
                raise ValueError("This recording has no microphone.")
            token = request.get("token", "")
            self.voice.use(take=self.take, token=token)
            if self.voice.preview != token:
                self.voice.preview = token
                if self.playing:
                    self.show()
        elif cmd == "importMusic":
            return library.import_music(directory=Path(self.take["directory"]), source=Path(request["source"]))
        elif cmd == "setMonitor":
            self.monitor_options(request)
            if self.playing:
                self.show()
        elif cmd == "playPause":
            self.monitor_options(request)
            self.playing = not self.playing
            if self.playing:
                self.show()
            else:
                self.stop_stream()
            return dict(playing=self.playing)
        elif cmd == "seekTake":
            self.position = max(0, min(request["timeSec"], self.timeline["takeDuration"] - 1 / 30))
            self.show()
        elif cmd == "reloadKeptRanges":
            self.reload(request["directory"])
            self.show()
        elif cmd == "previewCuts":
            timing = self.engine(
                command="computeTimeMap", duration=self.timeline["takeDuration"], cuts=request["cuts"]
            )
            if timing["editedDuration"] < 0.1:
                raise ValueError("Keep at least 0.1 seconds of your recording.")
            self.timeline = timing
            if self.playing:
                self.show()
            return timing
        elif cmd == "exportTake":
            self.reload(request["directory"])
            style = self.compose(request, exporting=True)
            style["captionLayer"] = request.get("captionLayer")
            style["musicDucking"] = request.get("musicDucking", [])
            token = request.get("voiceToken")
            if token and not self.voice:
                raise ValueError("The microphone is unavailable.")
            if request.get("extras", {}).get("voiceCleanup", {}).get("isEnabled") and self.voice and not token:
                raise ValueError("Finish cleaning the microphone before exporting.")
            result = export(
                graphics=request.get("graphics", []),
                take=self.voice.use(take=self.take, token=token) if token else self.take,
                style=style,
                timeline=self.timeline,
                progress=lambda value: self.send(dict(event="progress", value=value)),
            )
            self.last_export = Path(result["outputPath"])
            return result
        else:
            raise ValueError("Unknown command")
        return {}


def is_agent_render(root):
    return os.environ.get("BR_AGENT_RENDER") == "1" and root.resolve().name.startswith(".BlitzRecorder-Render-")


def main():
    import gi

    gi.require_version("Gdk", "3.0")
    gi.require_version("Gtk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import Gdk, Gio, GLib, Gtk, WebKit2

    if os.environ.get("XDG_SESSION_TYPE") != "wayland":
        gi.require_version("GdkX11", "3.0")
        from gi.repository import GdkX11
    preferences = (
        Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "blitzrecorder" / "library.json"
    )
    parser = argparse.ArgumentParser(prog="BlitzRecorder")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--smoke", type=Path, metavar="FIXTURE")
    options = parser.parse_args()
    if not options.output:
        options.output = Path(library.read(preferences).get("folder", Path.home() / "Videos/BlitzRecorder"))
    if options.smoke:
        sandbox = tempfile.TemporaryDirectory(prefix="BlitzRecorder Test ")
        options.output = Path(sandbox.name)
        os.environ["BR_TEST_BACKGROUND_FOLDER"] = str(options.output / "Backgrounds")
        if os.environ.get("BR_RECOVERY_CHECK") == "1":
            fixture = options.output / options.smoke.name
            shutil.copytree(options.smoke, fixture, symlinks=True)
        else:
            fixture = options.output / "take-sample"
            fixture.mkdir()
            for name in ("screen.mp4", "camera.mp4", "audio.m4a", "project.blitzrecorder.json", "take.json"):
                shutil.copyfile(options.smoke / name, fixture / name)
            for name in ("system-audio.m4a", "camera-2.mp4"):
                if (options.smoke / name).is_file():
                    shutil.copyfile(options.smoke / name, fixture / name)
            if (options.smoke / "portrait").is_dir():
                shutil.copytree(options.smoke / "portrait", options.output / "checks/portrait")
    GLib.set_application_name("BlitzRecorder")
    GLib.set_prgname("blitzrecorder")
    wayland_controls = None
    if not x11() and not is_agent_render(options.output):
        try:
            wayland_controls = WaylandControls(test=bool(options.smoke))
            if wayland_controls.remote:
                return
        except GLib.Error:
            pass
    window = Gtk.OffscreenWindow() if is_agent_render(options.output) else Gtk.Window(title="BlitzRecorder")
    icon = HERE / "AppIcon.png"
    window.set_icon_from_file(str(icon if icon.is_file() else HERE.parent.parent / "Resources/AppIcon.png"))
    window.set_size_request(850, 540)
    window.set_default_size(1380, 860)
    manager = WebKit2.UserContentManager()
    view = WebKit2.WebView.new_with_user_content_manager(manager)
    window.add(view)
    if options.smoke:
        view.get_settings().set_enable_write_console_messages_to_stdout(True)
    worker = ThreadPoolExecutor(max_workers=1)
    thumbnails = ThreadPoolExecutor(max_workers=1)
    audio_analysis = ThreadPoolExecutor(max_workers=1)
    speech = ThreadPoolExecutor(max_workers=1)
    voice_worker = ThreadPoolExecutor(max_workers=1)
    ready = False

    def deliver(data):
        if data.get("event") == "toggleControls" and studio.show_after_recording:
            data = dict(event="pauseShortcut")
        if view.get_uri() == UI.as_uri():
            view.evaluate_javascript(
                f"window.receiveStudioMessage({json.dumps(data)})", -1, None, None, None, None, None
            )
        return False

    studio = Studio(root=options.output, send=lambda data: GLib.idle_add(deliver, data), smoke=bool(options.smoke))

    restored = None

    def restore_window():
        nonlocal restored
        if restored:
            size, position, maximized = restored
            restored = None
            window.set_keep_above(False)
            window.set_decorated(True)
            window.set_size_request(850, 540)
            window.resize(*size)
            window.move(*position)
            if maximized:
                window.maximize()
        window.present()
        return False

    def hide_for_snapshot():
        ready = threading.Event()

        def hide():
            window.hide()
            GLib.timeout_add(160, ready.set)
            return False

        GLib.idle_add(hide)
        if not ready.wait(2):
            GLib.idle_add(restore_window)
            raise RuntimeError("The recorder could not hide for a clean snapshot. Try again.")
        return lambda: GLib.idle_add(restore_window)

    studio.hide_for_snapshot = hide_for_snapshot

    if wayland_controls:

        def show_capture():
            if studio.show_after_recording:
                studio.send(dict(event="pauseShortcut"))
            else:
                restore_window()

        def hide_for_recording():
            show = hide_for_snapshot()
            GLib.idle_add(wayland_controls.indicate)

            def restore():
                GLib.idle_add(wayland_controls.clear)
                show()

            return restore

        studio.hide_for_recording = hide_for_recording
        wayland_controls.connect(show=show_capture, stop=lambda: studio.send(dict(event="stopShortcut")))

    def recording_controls(mode):
        nonlocal restored
        if mode in ("window", "hidden"):
            restore_window()
            if mode == "hidden":
                window.iconify()
            return
        sizes = {
            "notes": (386, 472),
            "large": (386, 128),
            "discreet": (352, 50),
            "smallPrompt": (352, 97),
            "largePrompt": (386, 175),
            "windows": (386, 330),
        }
        if not studio.window_id or mode not in sizes:
            raise ValueError("Floating controls are unavailable for this display.")
        area = window.get_display().get_monitor_at_window(window.get_window()).get_workarea()
        width, height = sizes[mode]
        x, y = window.get_position()
        size = window.get_size()
        if restored:
            x += (size.width - width) // 2
            y += size.height - height
        else:
            restored = (size, (x, y), window.is_maximized())
            x = area.x + (area.width - width) // 2
            y = area.y + area.height - height - 40
            window.unmaximize()
            window.set_decorated(False)
            window.set_size_request(1, 1)
            window.set_keep_above(True)
        window.resize(width, height)
        window.move(
            max(area.x, min(x, area.x + area.width - width)), max(area.y, min(y, area.y + area.height - height))
        )
        window.present()

    def respond(request):
        try:
            if request.get("nativeCommand") == "chooseExportFolder":
                folder = Path(request["source"]).resolve()
                if not folder.is_dir() or not os.access(folder, os.W_OK):
                    raise ValueError("Choose a folder you can write to.")
                studio.export_folder = folder
                payload = dict(folder=str(folder))
            elif request.get("nativeCommand") == "addLibraryFolder":
                if studio.capture or studio.agent_render:
                    raise ValueError("Stop recording before changing folders.")
                payload = studio.locations(dict(action="add", folder=str(Path(request["source"]).resolve())))
            elif request.get("nativeCommand") == "chooseFolder":
                root = Path(request["source"]).resolve()
                if not root.is_dir() or not os.access(root, os.W_OK):
                    raise ValueError("Choose a folder you can write to.")
                preferences.parent.mkdir(parents=True, exist_ok=True)
                previous = studio.root
                if root != previous:
                    studio.locations(dict(action="add", folder=str(previous), brief=True))
                library.update(preferences, folder=str(root))
                studio.root = root
                studio.locations(dict(action="review", brief=True))
                payload = dict(folder=str(root))
            elif request.get("nativeCommand") == "transcribeTake":
                payload = studio.transcribe(request=request, worker=worker)
            elif request.get("nativeCommand") == "importVideo":
                payload = library.import_videos(sources=request["videos"], root=studio.root, engine=studio.engine)
            else:
                payload = studio.handle(request)
            reply = dict(ok=True, payload=payload)
        except Exception as exc:
            if request.get("nativeCommand") == "startRecording":
                GLib.idle_add(restore_window)
            reply = dict(ok=False, error=str(exc))
            print(exc, file=sys.stderr)
        if request.get("nativeCommand") == "stopRecording":
            GLib.idle_add(restore_window)
        studio.send(dict(requestId=request["requestId"], **reply))

    def message(manager, result):
        nonlocal ready
        if view.get_uri() != UI.as_uri():
            return
        request = json.loads(result.get_js_value().to_string())
        if studio.agent_render and request.get("nativeCommand") == "agentRenderFinished":
            (studio.root / "render-result").write_text(str(request.get("result", ""))[:512])
            Gtk.main_quit()
            return
        if options.smoke and request.get("nativeCommand") == "studioReady":
            ready = request.get("result") == "ready"
            print("BlitzRecorder check", request.get("result"), flush=True)
            Gtk.main_quit()
            return
        cmd = request.get("nativeCommand")
        if cmd in ("recordingControls", "dragRecordingControls"):
            try:
                if not studio.capture:
                    raise ValueError("No recording in progress.")
                if cmd == "recordingControls":
                    recording_controls(request["mode"])
                elif restored:
                    pointer = window.get_display().get_default_seat().get_pointer()
                    _, x, y = pointer.get_position()
                    window.begin_move_drag(1, x, y, Gtk.get_current_event_time())
                studio.send(dict(requestId=request["requestId"], ok=True, payload={}))
            except Exception as exc:
                studio.send(dict(requestId=request["requestId"], ok=False, error=str(exc)))
            return
        if cmd in ("copyText", "openCompanion", "openBlitzReels", "openDJILuts", "openLuttie"):
            try:
                if not options.smoke:
                    if cmd == "copyText":
                        clipboard = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
                        clipboard.set_text(request["text"], -1)
                        clipboard.store()
                    else:
                        links = {
                            "openCompanion": "https://blitzrecorder.com",
                            "openBlitzReels": "https://blitzreels.com",
                            "openLuttie": "https://luttie.app/luts/webcam-luts?ref=blitzrecorder.com",
                            "openDJILuts": "https://www.dji.com/lut",
                        }
                        Gio.AppInfo.launch_default_for_uri(links[cmd], None)
                studio.send(dict(requestId=request["requestId"], ok=True, payload={}))
            except Exception as exc:
                studio.send(dict(requestId=request["requestId"], ok=False, error=str(exc)))
            return
        if options.smoke and cmd == "snapshot":
            name = request["name"]
            if name not in (
                "Recordings",
                "Editor",
                "Motion",
                "Export",
                "Advanced",
                "BlitzReels",
                "Capture",
                "Settings",
                "Shared",
                "Cleanup",
                "Angles",
                "Voice",
                "Guides",
                "Files",
                "Selection",
                "Timeline",
                "Transcript",
                "Formats",
                "Crop",
                "Color",
                "Text",
                "Privacy",
                "Background",
                "Layout",
                "Audio",
                "Recording",
                "Scenes",
                "LiveNotes",
                "CallNotes",
                "Returned",
                "Transcription",
                "Speakers",
                "iPhone",
                "PhoneEditor",
                "WindowRecording",
                "Windows",
                "Popout",
                "Cutout",
            ):
                return

            def snapshot_ready(webview, result):
                try:
                    webview.get_snapshot_finish(result).write_to_png(name + ".png")
                    reply = dict(ok=True, payload={})
                except Exception as exc:
                    reply = dict(ok=False, error=str(exc))
                studio.send(dict(requestId=request["requestId"], **reply))

            view.get_snapshot(WebKit2.SnapshotRegion.VISIBLE, WebKit2.SnapshotOptions.NONE, None, snapshot_ready)
            return
        if options.smoke and cmd == "importVideo":
            request["videos"] = (
                [
                    str(studio.root / "checks" / "portrait" / "sync" / (name + ".mp4"))
                    for name in ("Room A", "Room B", "Silent")
                ]
                if request.get("batch")
                else [str(fixture / "export.mp4")]
            )
        elif options.smoke and cmd == "importMusic":
            request["source"] = str(fixture / "audio.m4a")
        elif cmd == "chooseExportFolder" and options.smoke:
            request["source"] = str(studio.root / "checks/portrait/exports/Copies")
        elif cmd == "addLibraryFolder" and options.smoke:
            request["source"] = str(studio.root / "checks/portrait")
        elif cmd in ("importVideo", "importMusic", "chooseFolder", "chooseExportFolder", "addLibraryFolder"):
            folder = cmd in ("chooseFolder", "chooseExportFolder", "addLibraryFolder")
            music = cmd == "importMusic"
            dialog = Gtk.FileChooserDialog(
                title="Export folder"
                if cmd == "chooseExportFolder"
                else "Add library folder"
                if cmd == "addLibraryFolder"
                else "Recordings folder"
                if folder
                else "Add music"
                if music
                else "Import video",
                transient_for=window,
                action=Gtk.FileChooserAction.SELECT_FOLDER if folder else Gtk.FileChooserAction.OPEN,
            )
            dialog.add_buttons(
                "Cancel", Gtk.ResponseType.CANCEL, "Choose" if folder else "Import", Gtk.ResponseType.OK
            )
            if folder:
                dialog.set_current_folder(
                    str(studio.export_folder or studio.root) if cmd == "chooseExportFolder" else str(studio.root)
                )
            else:
                file_filter = Gtk.FileFilter()
                file_filter.set_name("Music" if music else "Videos")
                file_filter.add_mime_type("audio/*" if music else "video/*")
                dialog.add_filter(file_filter)
            videos = cmd == "importVideo"
            if videos:
                dialog.set_select_multiple(True)
                dialog.set_title("Import videos")
            selected = dialog.get_filenames() if dialog.run() == Gtk.ResponseType.OK else []
            dialog.destroy()
            if not selected:
                studio.send(dict(requestId=request["requestId"], ok=True, payload={}))
                return
            if videos:
                request["videos"] = selected
            else:
                request["source"] = selected[0]
        if cmd == "startRecording" and request.get("minimize") and not options.smoke:
            if not (
                wayland_controls
                and request.get("screen") == "portal"
                and not request.get("portalWindow")
                and not request.get("includesRecorderUI")
            ):
                window.iconify()

        executor = {
            "prepareVoice": voice_worker,
            "thumbnail": thumbnails,
            "sourceFrame": thumbnails,
            "transcribeTake": speech,
            "audioLevels": audio_analysis,
        }.get(cmd, worker)
        executor.submit(respond, request)

    manager.connect("script-message-received::studio", message)
    manager.register_script_message_handler("studio")
    window.connect("destroy", Gtk.main_quit)
    view.load_uri(UI.as_uri())
    window.show_all()
    if x11() and isinstance(window.get_window(), GdkX11.X11Window):
        studio.window_id = window.get_window().get_xid()
    if options.smoke:
        GLib.timeout_add_seconds(330, Gtk.main_quit)
    Gtk.main()
    studio.voice = None
    voice_worker.shutdown(wait=True, cancel_futures=True)
    speech.shutdown(wait=True, cancel_futures=True)
    worker.shutdown(wait=True, cancel_futures=True)
    thumbnails.shutdown(wait=True, cancel_futures=True)
    audio_analysis.shutdown(wait=True, cancel_futures=True)
    studio.close()
    if options.smoke:
        try:
            if not ready:
                raise SystemExit("The WebKit edit test failed")
            if os.environ.get("BR_RECOVERY_CHECK") == "1":
                return
            if os.environ.get("BR_PHONE_TEST_PORT"):
                takes = list(options.output.glob("take-*/iPhone/*.mov"))
                if len(takes) != 1:
                    raise RuntimeError("The iPhone camera recording was not imported")
                shutil.copytree(takes[0].parent.parent, Path(os.environ["BR_PHONE_OUTPUT"]) / "Phone")
                return
            if os.environ.get("BR_TRANSFER_PATH"):
                destination = Path(os.environ["BR_TRANSFER_PATH"])
                if (options.output / "checks/portrait").is_dir():
                    shutil.copytree(options.output / "checks/portrait", destination / "Portrait")
                for project in options.output.glob("*/project.blitzrecorder.json"):
                    shutil.copytree(project.parent, destination / project.parent.name)
            for filename, name in [
                ("export.mp4", "edit"),
                ("export-2.mp4", "effects"),
                ("export-3.mp4", "music"),
                ("export.mov", "voice"),
                ("export.m4v", "apple"),
            ]:
                with (
                    (fixture / filename).open("rb") as source,
                    Path(f"studio-{name}{Path(filename).suffix}").open("xb") as output,
                ):
                    shutil.copyfileobj(source, output)
        finally:
            sandbox.cleanup()


if __name__ == "__main__":
    main()
