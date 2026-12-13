import base64
import os
import subprocess
import tempfile
import threading
import time
from array import array
from collections import deque

RATE = 48000
FRAME = 4


class Input:
    def __init__(self, command):
        self.data = bytearray()
        self.lock = threading.Lock()
        self.ready = threading.Event()
        self.start = None
        self.error = None
        self.closed = False
        self.source = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.thread = threading.Thread(target=self.read, daemon=True)
        self.thread.start()

    def read(self):
        try:
            while not self.closed:
                block = os.read(self.source.stdout.fileno(), 16384)
                if not block:
                    if not self.closed:
                        self.error = "An audio device stopped sending samples."
                    break
                with self.lock:
                    if self.start is None:
                        self.start = time.monotonic() - min(0.03, len(block) / (RATE * FRAME))
                    if len(self.data) > RATE * FRAME * 12:
                        self.error = "The audio encoder fell behind the video."
                        break
                    self.data.extend(block)
                self.ready.set()
        finally:
            self.ready.set()

    def align(self, start):
        with self.lock:
            skip = max(0, round((start - self.start) * RATE)) * FRAME
            del self.data[:skip]

    def take(self, frames):
        with self.lock:
            count = min(frames, len(self.data) // FRAME) * FRAME
            value = self.data[:count]
            del self.data[:count]
            return value.ljust(frames * FRAME, b"\x00")

    def close(self):
        self.closed = True
        if self.source.poll() is None:
            self.source.terminate()
            try:
                self.source.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.source.kill()
                self.source.wait()
        self.thread.join()
        self.source.stdout.close()


def encoder(*, names, directory):
    filters = []
    mics = []
    outputs = {}
    for index, name in enumerate(names):
        stream = f"track{index}"
        route = f"[0:a]pan=stereo|c0=c{2 * index}|c1=c{2 * index + 1}"
        if name.startswith("microphone-"):
            route += f",asplit=2[mic{index}]"
            mics.append(f"[mic{index}]")
        filters.append(f"{route}[{stream}]")
        outputs[name] = f"[{stream}]"
    if mics:
        filters.append("".join(mics) + f"amix=inputs={len(mics)}:normalize=1:duration=longest[mix]")
        outputs["audio.m4a"] = "[mix]"
    args = [
        "ffmpeg",
        "-v",
        "error",
        "-nostdin",
        "-f",
        "s16le",
        "-ar",
        str(RATE),
        "-ac",
        str(2 * len(names)),
        "-probesize",
        "32",
        "-analyzeduration",
        "1",
        "-i",
        "pipe:0",
        "-filter_complex",
        ";".join(filters),
    ]
    for name, stream in outputs.items():
        args += [
            "-map",
            stream,
            "-c:a",
            "aac",
            "-b:a",
            "192k",
            "-movflags",
            "+frag_keyframe+empty_moov+default_base_moof",
            "-frag_duration",
            "1000000",
            "-flush_packets",
            "1",
            directory / name,
        ]
    return args, [directory / name for name in outputs]


class LiveAudioTap:
    def __init__(self):
        self.lock = threading.Lock()
        self.blocks = deque()
        self.frames = 0

    def append(self, *, frame, block):
        count = len(next(iter(block.values()))) // FRAME
        with self.lock:
            self.blocks.append((frame, block))
            self.frames += count
            while self.frames > 20 * RATE and len(self.blocks) > 1:
                _, oldest = self.blocks.popleft()
                self.frames -= len(next(iter(oldest.values()))) // FRAME

    def drain(self):
        with self.lock:
            blocks, self.blocks = self.blocks, deque()
            self.frames = 0
        if not blocks:
            return []
        audio = {}
        for _, block in blocks:
            for name, samples in block.items():
                audio.setdefault(name, bytearray()).extend(samples)
        system = audio.pop("system-audio.m4a", None)
        sources = {}
        if system:
            sources["systemAudio"] = system
        if len(audio) == 1:
            sources["microphone"] = next(iter(audio.values()))
        elif audio:
            streams = [memoryview(buffer).cast("h") for buffer in audio.values()]
            sources["microphone"] = array("h", (sum(group) // len(streams) for group in zip(*streams)))
        return [
            dict(source=source, start=blocks[0][0] / RATE, pcm=base64.b64encode(samples).decode("ascii"))
            for source, samples in sources.items()
        ]


class AudioCapture:
    def __init__(self, *, sources, directory, live_notes):
        self.live = LiveAudioTap() if live_notes else None
        self.inputs = {}
        self.frames = 0
        self.error = None
        self.errors = tempfile.TemporaryFile()
        self.process = None
        self.names = list(sources)
        try:
            self.resume(sources)
            args, self.files = encoder(names=list(self.inputs), directory=directory)
            self.process = subprocess.Popen(args, stdin=subprocess.PIPE, stderr=self.errors)
        except Exception:
            self.close()
            raise

    def resume(self, sources):
        if self.names != list(sources):
            raise ValueError("Restore the audio devices used at the start of this recording.")
        self.base = self.frames
        self.inputs = {}
        try:
            for name, command in sources.items():
                self.inputs[name] = Input(command)
            deadline = time.monotonic() + 8
            for name, track in self.inputs.items():
                if not track.ready.wait(max(0, deadline - time.monotonic())) or not track.start or track.error:
                    label = "system audio" if name == "system-audio.m4a" else "microphone"
                    raise RuntimeError(f"No {label} samples. Check your selected devices and audio permissions.")
        except Exception:
            self.pause()
            self.inputs = {}
            raise

    @property
    def interrupted(self):
        return self.error or self.process.poll() is not None or any(t.error for t in self.inputs.values())

    def pause(self):
        for track in self.inputs.values():
            if not track.closed:
                track.close()
            self.error = self.error or track.error

    def start(self, clock):
        for track in self.inputs.values():
            track.align(clock)

    def advance(self, seconds, *, final=False):
        if self.error:
            return 0
        length = self.base + round(seconds * RATE) - self.frames
        if not final:
            length = min(length, *(len(track.data) // FRAME for track in self.inputs.values()))
        peak = 0
        while length > 0:
            count = min(length, RATE // 2)
            stride = len(self.inputs)
            buffer = bytearray(count * stride * FRAME)
            dest = memoryview(buffer).cast("I")
            block = {}
            for i, (name, track) in enumerate(self.inputs.items()):
                samples = memoryview(track.take(count))
                dest[i::stride] = samples.cast("I")
                if self.live:
                    block[name] = samples
                if name != "system-audio.m4a":
                    signed = samples.cast("h")
                    peak = max(peak, max(signed), -min(signed))
            try:
                self.process.stdin.write(buffer)
            except BrokenPipeError:
                self.error = "Could not write the audio tracks."
                break
            if self.live:
                self.live.append(frame=self.frames, block=block)
            self.frames += count
            length -= count
        return peak / 32768

    def close(self):
        if self.errors.closed:
            return
        self.pause()
        if self.process:
            try:
                self.process.stdin.close()
            except BrokenPipeError:
                pass
            try:
                self.process.wait(timeout=12)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.errors.seek(0)
        error = self.errors.read().decode(errors="replace")[-500:]
        self.errors.close()
        if self.process and self.process.returncode:
            self.error = error or "Could not encode the captured audio."
        for track in self.inputs.values():
            self.error = self.error or track.error
