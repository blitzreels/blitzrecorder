#!/usr/bin/python3
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading

from media import Capture, FFMPEG, export, frames, levels, probe, render_args, run, source_args

HERE = Path(__file__).resolve().parent
BRIDGE = HERE / "StudioBridgeCLI"
UI = HERE / "ui/studio.html"
if not BRIDGE.exists():
    BRIDGE = HERE / ".build/debug/StudioBridgeCLI"
    UI = HERE.parent / "WindowsStudio/ui/studio.html"


class Studio:
    def __init__(self, *, root, send, smoke=False):
        root.mkdir(parents=True, exist_ok=True)
        self.root = root.resolve()
        self.send = send
        self.smoke = smoke
        self.capture = self.stream = self.take = None
        self.style = {}
        self.playing = False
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
        if not target.is_relative_to(self.root) or not target.is_dir():
            raise ValueError("Choose a recording in the Studio library.")
        return target

    def stop_stream(self):
        process, self.stream = self.stream, None
        if process and process.poll() is None:
            process.kill()
            process.wait()

    def stream_frames(self, *, args, playback, still=False):
        self.stop_stream()
        process = subprocess.Popen(args, stdout=subprocess.PIPE)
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
                self.send(dict(event="frame", mode="playback" if playback else "preview",
                               timeSec=self.position, dataUrl=image))
                count += 1
            process.stdout.close()
            status = process.wait()
            if self.stream is process:
                if status or not count:
                    self.send(dict(event="mediaError", error="Cannot display frames. Check video and audio devices."))
                if playback and not still:
                    self.playing = False
                    self.position = 0
                    self.send(dict(event="playbackState", playing=False, ended=not status))

        threading.Thread(target=consume, daemon=True).start()

    def show(self):
        args = render_args(take=self.take, style=self.style, timeline=self.timeline,
                           preview=True, start=self.position, still=not self.playing)
        self.stream_frames(args=args, playback=True, still=not self.playing)

    def reload(self, path):
        self.take = self.engine(command="openTake", directory=str(path))["take"]
        video = self.take.get("screenPath") or self.take.get("cameraPath")
        if not video:
            raise ValueError("Recording has no video")
        duration = float(probe(Path(video))["format"]["duration"])
        self.timeline = self.engine(command="computeTimeMap", duration=duration, cuts=self.take["cuts"])
        self.audio = self.take.get("microphonePath") or self.take.get("systemAudioPath")

    def finish(self):
        capture, self.capture = self.capture, None
        capture.finish()
        run([BRIDGE, "--finalize", capture.directory])
        return {"takeDir": str(capture.directory)}

    def close(self):
        self.stop_stream()
        try:
            if self.capture:
                self.finish()
        finally:
            self.bridge.stdin.close()
            self.bridge.wait()
            self.bridge.stdout.close()

    def handle(self, request):
        cmd = request.get("nativeCommand")
        if "directory" in request:
            request["directory"] = str(self.directory(request["directory"]))
        if not cmd:
            if request["command"] == "listTakes":
                request["root"] = str(self.root)
            if request["command"] == "importWhisperJson":
                raise ValueError("Use local transcription")
            return self.engine(**request)
        if cmd == "getInit":
            return dict(outputRoot=str(self.root), targets=[dict(index=0, label="Desktop (X11)")], smoke=self.smoke)
        if cmd == "setSceneStyle":
            self.style = request
            if self.take and not self.playing:
                self.show()
        elif cmd == "startPreview":
            if self.capture:
                raise RuntimeError("Already recording")
            self.stop_stream()
            sources = source_args({"camera": request["camera"]})
            args = FFMPEG + sum(sources.values(), [])
            graph = "[0:v]fps=10,scale=800:-2[desktop]"
            if request["camera"]:
                graph += ";[1:v]scale=200:-2[cam];[desktop][cam]overlay=W-w-20:H-h-20"
            else:
                graph += ";[desktop]null"
            args += ["-filter_complex", graph, "-f", "image2pipe", "-vcodec", "mjpeg", "pipe:1"]
            self.stream_frames(args=args, playback=False)
        elif cmd == "startRecording":
            if self.capture:
                raise RuntimeError("Already recording")
            self.stop_stream()
            self.capture = Capture(root=self.root, request=request)
            return {"takeDir": str(self.capture.directory)}
        elif cmd == "stopRecording":
            return self.finish()
        elif cmd == "closePlayback" or cmd == "stopPreview":
            self.stop_stream()
            self.playing = False
            self.take = None
        elif cmd == "openTakePlayback":
            self.stop_stream()
            self.take = None
            self.position, self.playing = 0, False
            self.style = request
            self.reload(request["directory"])
            self.show()
            peaks, self.db = levels(self.audio)
            return dict(durationSec=self.timeline["takeDuration"], peaks=peaks,
                        hasCamera=bool(self.take.get("cameraPath")))
        elif cmd == "revealInExplorer":
            subprocess.Popen(["xdg-open", self.directory(request["path"])])
        elif not self.take or not Path(request.get("directory", self.take["directory"])).samefile(self.take["directory"]):
            raise ValueError("Open a recording first")
        elif cmd == "playPause":
            self.playing = not self.playing
            if self.playing:
                self.show()
            else:
                self.stop_stream()
            return dict(playing=self.playing)
        elif cmd == "seekTake":
            self.position = max(0, min(request["timeSec"], self.timeline["takeDuration"] - 1/30))
            self.show()
        elif cmd == "reloadKeptRanges":
            self.reload(request["directory"])
            self.show()
        elif cmd == "detectSilence":
            if not self.db:
                raise ValueError("Recording has no audio")
            result = self.engine(command="detectSilenceCuts", directory=request["directory"], rmsDb=self.db,
                                 frameDuration=.05, thresholdDb=request["thresholdDb"],
                                 minimumDuration=request["minimumDuration"])
            self.reload(request["directory"])
            self.show()
            return result
        elif cmd == "transcribeTake":
            model = os.environ.get("WHISPER_MODEL")
            if not model or not self.audio:
                raise ValueError("Transcription needs audio, whisper-cli and WHISPER_MODEL set to a local model.")
            with tempfile.TemporaryDirectory() as tmp:
                wav = str(Path(tmp) / "audio.wav")
                run(FFMPEG + ["-i", self.audio, "-ar", "16000", "-ac", "1", wav])
                run(["whisper-cli", "-m", model, "-f", wav, "-ojf", "-of", wav])
                return self.engine(command="importWhisperJson", directory=request["directory"],
                                   whisperJsonPath=wav+".json", duration=self.timeline["takeDuration"])
        elif cmd == "exportTake":
            self.reload(request["directory"])
            return export(take=self.take, style=request, timeline=self.timeline)
        else:
            raise ValueError("Unknown command")
        return {}


def main():
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import GLib, Gtk, WebKit2
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=Path.home() / "Videos/BlitzRecorder")
    parser.add_argument("--smoke", type=Path, metavar="FIXTURE")
    options = parser.parse_args()
    if options.smoke:
        sandbox = tempfile.TemporaryDirectory(prefix="Studio Smoke ")
        options.output = Path(sandbox.name)
        fixture = options.output / "take-studio-smoke"
        fixture.mkdir()
        for name in ("screen.mp4", "camera.mp4", "audio.m4a", "project.blitzrecorder.json", "take.json"):
            shutil.copyfile(options.smoke / name, fixture / name)
    window = Gtk.Window(title="BlitzRecorder")
    window.set_default_size(1380, 860)
    manager = WebKit2.UserContentManager()
    view = WebKit2.WebView.new_with_user_content_manager(manager)
    window.add(view)
    worker = ThreadPoolExecutor(max_workers=1)
    ready = False

    def deliver(data):
        if view.get_uri() == UI.as_uri():
            view.evaluate_javascript(f"window.receiveStudioMessage({json.dumps(data)})", -1, None, None, None, None, None)
        return False

    studio = Studio(root=options.output, send=lambda data: GLib.idle_add(deliver, data), smoke=bool(options.smoke))

    def respond(request):
        try:
            reply = dict(ok=True, payload=studio.handle(request))
        except Exception as exc:
            reply = dict(ok=False, error=str(exc))
            print(exc, file=sys.stderr)
        studio.send(dict(requestId=request["requestId"], **reply))

    def message(manager, result):
        nonlocal ready
        if view.get_uri() != UI.as_uri():
            return
        request = json.loads(result.get_js_value().to_string())
        if options.smoke and request.get("nativeCommand") == "studioReady":
            ready = request.get("result") == "ready"
            print("Studio check", request.get("result"), flush=True)
            Gtk.main_quit()
            return
        worker.submit(respond, request)

    manager.connect("script-message-received::studio", message)
    manager.register_script_message_handler("studio")
    window.connect("destroy", Gtk.main_quit)
    view.load_uri(UI.as_uri())
    window.show_all()
    if options.smoke:
        GLib.timeout_add_seconds(30, Gtk.main_quit)
    Gtk.main()
    worker.shutdown(wait=True, cancel_futures=True)
    studio.close()
    if options.smoke:
        try:
            if not ready:
                raise SystemExit("The WebKit edit test failed")
            with (fixture / "export.mp4").open("rb") as source, Path("studio-edit.mp4").open("xb") as output:
                shutil.copyfileobj(source, output)
        finally:
            sandbox.cleanup()


if __name__ == "__main__":
    main()
