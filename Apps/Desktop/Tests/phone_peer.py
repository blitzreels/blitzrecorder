import base64
import hashlib
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path


def b64(data):
    return base64.b64encode(data).decode()


def listener():
    server = socket.socket()
    server.settimeout(20)
    server.bind(("127.0.0.1", 0))
    server.listen(1)
    return server


def packet(frame):
    return b"\x02" + struct.pack(">I", len(frame)) + frame


def capabilities():
    fmt = dict(
        id="main",
        width=1920,
        height=1080,
        frameRates=[24, 30, 60],
        colorModes=["standard"],
        supportsStabilization=True,
        supportsHDR=False,
        supportsCinematicVideo=False,
    )
    lens = dict(
        lens="wide",
        supportedFormats=[fmt],
        supportedCaptureProfiles=[],
        supportsTorch=True,
        minimumZoomFactor=1,
        maximumZoomFactor=6,
        supportsManualFocus=True,
        supportsFocusLock=True,
        supportsManualExposure=True,
        supportsExposureLock=True,
        supportsWhiteBalanceLock=True,
        supportsManualWhiteBalance=True,
        supportedStabilizationModes=["auto", "standard", "off"],
        minimumExposureBias=-3,
        maximumExposureBias=3,
        minimumISO=25,
        maximumISO=3000,
        minimumShutterDurationSeconds=0.0001,
        maximumShutterDurationSeconds=0.04,
        supportsCinematicVideo=False,
    )
    return dict(
        deviceName="Test iPhone",
        supportedLenses=["wide"],
        lensCapabilities=[lens],
        supportedRotationDegrees=[0, 90, 180, 270],
        **{k: v for k, v in lens.items() if k != "lens"},
    )


class Companion:
    def __init__(self, *, root, ffmpeg):
        self.root = root
        self.ffmpeg = ffmpeg
        self.device = str(uuid.uuid4()).upper()
        self.server = listener()
        self.port = self.server.getsockname()[1]
        self.fingerprint = None
        self.peer = None
        self.write_lock = threading.Lock()
        self.sequence = 0
        self.codec = None
        self.prepare()

    def prepare(self):
        movie = self.root / "full resolution.mov"
        subprocess.run(
            [
                self.ffmpeg,
                "-y",
                "-v",
                "error",
                "-f",
                "lavfi",
                "-i",
                "testsrc2=s=640x360:r=30:d=12",
                "-c:v",
                "libx264",
                "-threads",
                "2",
                "-preset",
                "ultrafast",
                "-crf",
                "18",
                str(movie),
            ],
            check=True,
        )
        self.original = movie.read_bytes()
        self.digest = hashlib.sha256(self.original).hexdigest()
        payload = subprocess.check_output(
            [
                self.ffmpeg,
                "-v",
                "error",
                "-f",
                "lavfi",
                "-i",
                "testsrc2=s=320x180:r=30:d=1",
                "-frames:v",
                "1",
                "-c:v",
                "libx264",
                "-threads",
                "1",
                "-tune",
                "zerolatency",
                "-f",
                "h264",
                "-",
            ]
        )
        nals = [part for part in re.split(b"\x00\x00\x00?\x01", payload) if part]
        sps = next(part for part in nals if part[0] & 31 == 7)
        pps = next(part for part in nals if part[0] & 31 == 8)
        slices = b"".join(struct.pack(">I", len(part)) + part for part in nals if part[0] & 31 == 5)
        assert slices
        self.codec = struct.pack(">H", len(sps)) + sps + struct.pack(">H", len(pps)) + pps + slices

    def video(self):
        self.sequence += 1
        data = struct.pack(">BBHHQdd", 1, 15, 320, 180, self.sequence, self.sequence / 30, 1 / 30)
        frame = packet(data + self.codec)
        with self.write_lock:
            self.peer.sendall(frame[:3])
            self.peer.sendall(frame[3:])

    def send(self, name, **values):
        with self.write_lock:
            self.peer.sendall(json.dumps({name: values}, separators=(",", ":")).encode() + b"\n")

    def read(self, expected):
        value = json.loads(self.reader.readline(1 << 20))
        assert list(value) == [expected], list(value)
        return value[expected]

    def greet(self, *, requires_code):
        self.peer, _ = self.server.accept()
        self.peer.settimeout(15)
        self.peer.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.reader = self.peer.makefile("rb")
        hello = self.read("hello")
        assert hello["protocolVersion"] == 2 and hello["macName"]
        self.identity = hello["macIdentity"]
        public = base64.b64decode(self.identity["publicKeyData"])
        fingerprint = hashlib.sha256(public).hexdigest()
        assert self.identity["publicKeyFingerprint"] == fingerprint
        assert self.fingerprint in (None, fingerprint)
        self.fingerprint = fingerprint
        self.nonce = os.urandom(32)
        self.send(
            "pairingChallenge",
            _0=dict(
                deviceID=self.device,
                deviceName="Test iPhone",
                shortCode="",
                challengeNonce=b64(self.nonce),
                requiresShortCode=requires_code,
                createdAt="2026-03-10T12:00:00Z",
            ),
        )

    def accept(self, code):
        pair = self.read("pair")
        assert pair["macIdentity"] == self.identity and pair["shortCode"] == code
        proof = pair["proof"]
        assert base64.b64decode(proof["challengeNonce"]) == self.nonce
        signature = base64.b64decode(proof["signatureData"])
        assert len(signature) == 64
        public = base64.b64decode(self.identity["publicKeyData"])
        data = b"\x00".join(
            [
                b"BlitzRecorderRemoteCameraPairing:v1",
                b"2",
                self.device.lower().encode(),
                self.fingerprint.encode(),
                self.nonce,
            ]
        )
        (self.root / "packet").write_bytes(data)
        (self.root / "key.der").write_bytes(bytes.fromhex("302a300506032b6570032100") + public)
        (self.root / "signature").write_bytes(signature)
        subprocess.run(
            [
                os.environ.get("BR_CHECK_OPENSSL", "openssl"),
                "pkeyutl",
                "-verify",
                "-pubin",
                "-inkey",
                "key.der",
                "-keyform",
                "DER",
                "-in",
                "packet",
                "-rawin",
                "-sigfile",
                "signature",
            ],
            cwd=self.root,
            check=True,
        )
        self.send(
            "paired",
            _0=dict(
                deviceID=self.device,
                deviceName="Test iPhone",
                publicKeyFingerprint=self.fingerprint,
                trustedAt="2026-03-10T12:00:00Z",
            ),
        )
        self.read("requestCapabilities")
        self.send("capabilities", _0=capabilities())

    def ready(self):
        self.send("stopped", takeID=self.take, deviceStopTime=100, durationSeconds=12)
        name = "../../ignored.mov"
        self.send(
            "transferReady",
            takeID=self.take,
            byteCount=len(self.original),
            fileName=name,
            manifest=dict(
                takeID=self.take,
                recordingID=self.take,
                byteCount=len(self.original),
                fileName=name,
                durationSeconds=12,
                resumeOffset=0,
                settings=self.settings,
                captureProfileID="automatic",
            ),
        )

    def chunk(self, *, offset, end):
        self.send(
            "transferChunk",
            takeID=self.take,
            offset=offset,
            data=b64(self.original[offset:end]),
            isFinal=end == len(self.original),
        )
        reply = self.read("transferAck")
        assert reply["takeID"] == self.take and reply["receivedByteCount"] == end

    def complete(self, digest):
        self.send("transferComplete", takeID=self.take, byteCount=len(self.original), sha256=digest)

    def transfer(self, offset):
        with listener() as server:
            token = os.urandom(32).hex()
            self.send(
                "transferChannel",
                takeID=self.take,
                port=server.getsockname()[1],
                token=token,
                offset=offset,
                byteCount=len(self.original),
            )
            with server.accept()[0] as raw:
                raw.settimeout(15)
                assert raw.makefile("rb").readline(128) == ("BLITZFILE1 " + token + "\n").encode()
                self.complete(self.digest)
                raw.sendall(self.original[offset:])

    def hangup(self):
        if self.peer:
            self.reader.close()
            self.peer.close()
            self.peer = None


class Desktop:
    def __init__(self, *, cli, root):
        self.process = subprocess.Popen(
            [str(cli), "--bridge"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            env=dict(os.environ, BR_TEST_BACKGROUND_FOLDER=str(root / "Backgrounds")),
        )

    def send(self, action="state", **values):
        self.process.stdin.write(json.dumps(dict(command="desktopPhone", action=action, **values)) + "\n")
        self.process.stdin.flush()
        result = json.loads(self.process.stdout.readline())
        assert result["ok"], result.get("error")
        return result["payload"]

    def wait(self, phase):
        start = time.monotonic()
        while True:
            state = self.send()
            if state["phase"] == phase:
                return state
            if state["phase"] == "error" or time.monotonic() - start > 20:
                raise RuntimeError((phase, state["phase"], state["error"]))
            time.sleep(0.03)

    def connect(self, phone, *, code):
        self.send("connect", host="127.0.0.1", port=phone.port)
        phone.greet(requires_code=bool(code))
        if code:
            self.wait("code")
            self.send("pair", code=code)
        phone.accept(code)
        self.wait("ready")
        for _ in range(120):
            phone.video()
            state = self.send(sequence=0)
            if state["monitor"]["ready"]:
                assert state["monitor"]["image"].startswith("data:image/jpeg;base64,")
                assert state["monitor"]["width"] == 320 and state["monitor"]["height"] == 180
                return state
            time.sleep(0.035)
        raise RuntimeError(state["monitor"])

    def start(self, phone, *, folder):
        state = self.send()
        assert state["capabilities"]["supportsTorch"]
        settings = dict(state["settings"], focusMode="manual", focusPosition=0.76)
        self.send("settings", settings=settings)
        phone.settings = phone.read("applySettings")["_0"]
        assert phone.settings["focusMode"] == "manual" and phone.settings["focusPosition"] == 0.76
        self.send(
            "hud",
            hud=dict(
                isRecording=False,
                isPaused=False,
                micLevel=0.4,
                isMicMuted=False,
                isMicClipping=False,
                highQualityMonitor=True,
                teleprompterText="A test.",
            ),
        )
        assert phone.read("updateStudioHUD")["_0"]["teleprompterText"] == "A test."
        self.send("prepare")
        phone.take = phone.read("prepare")["_0"]["takeID"]
        phone.send("prepared", takeID=phone.take, deviceStartTime=42)
        self.wait("prepared")
        self.send("start")
        assert phone.read("start")["_0"]["takeID"] == phone.take
        phone.send("started", takeID=phone.take, deviceStartTime=43)
        self.wait("recording")
        self.send("bind", directory=str(folder), angle=1, camera=state["monitor"]["id"], elapsed=0, fps=30)
        phone.send("studioAction", _0="markMoment")
        phone.send("studioAction", _0="togglePause")
        self.send("pause", paused=True)
        time.sleep(0.15)
        assert self.send(consume=True)["actions"] == ["markMoment", "togglePause"]
        assert self.send(consume=True)["actions"] == []
        self.send("pause", paused=False)
        self.send("stop")
        assert phone.read("stop")["_0"]["takeID"] == phone.take
        phone.ready()
        assert phone.read("requestTransfer") == dict(takeID=phone.take, resumeOffset=0)

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=10)
        assert self.process.returncode == 0


def check(*, cli, ffmpeg, root):
    phone = Companion(root=root, ffmpeg=ffmpeg)
    client = Desktop(cli=cli, root=root)
    try:
        for index, mode in enumerate(["resume", "checksum"]):
            folder = root / ("take-" + mode)
            folder.mkdir()
            (folder / "project.blitzrecorder.json").write_text("{}")
            camera = folder / "camera.mp4"
            subprocess.run(
                [
                    ffmpeg,
                    "-v",
                    "error",
                    "-f",
                    "lavfi",
                    "-i",
                    "color=red:s=320x180:r=30:d=1.5",
                    "-c:v",
                    "libx264",
                    "-threads",
                    "1",
                    "-movflags",
                    "+frag_keyframe+empty_moov",
                    str(camera),
                ],
                check=True,
            )
            preview = camera.read_bytes()
            if index == 0:
                client.connect(phone, code="457821")
            client.start(phone, folder=folder)
            if mode == "resume":
                phone.chunk(offset=0, end=98304)
                phone.hangup()
                client.wait("error")
                client.close()
                client = Desktop(cli=cli, root=root)
                state = client.connect(phone, code="")
                assert state["pending"][0]["received"] == 98304
                client.send("retry", id=phone.take)
                assert phone.read("requestTransfer") == dict(takeID=phone.take, resumeOffset=98304)
                phone.transfer(98304)
            else:
                for offset in range(0, len(phone.original), 262144):
                    phone.chunk(offset=offset, end=min(offset + 262144, len(phone.original)))
                phone.complete("1" * 64)
                state = client.wait("error")
                assert "checksum" in state["error"], state
                assert camera.read_bytes() == preview
                assert state["pending"][0]["received"] == 0
                client.send("retry", id=phone.take)
                assert phone.read("requestTransfer") == dict(takeID=phone.take, resumeOffset=0)
                for offset in range(0, len(phone.original), 262144):
                    phone.chunk(offset=offset, end=min(offset + 262144, len(phone.original)))
                phone.complete(phone.digest)
            assert not client.wait("imported")["pending"]
            assert phone.read("transferAck") == dict(takeID=phone.take, receivedByteCount=len(phone.original))
            assert (folder / "iPhone" / (phone.take + ".mov")).read_bytes() == phone.original
            assert (folder / "iPhone" / (phone.take + "-preview.mp4")).read_bytes() == preview
            assert not (root / "ignored.mov").exists()
            decoded = subprocess.check_output(
                [ffmpeg, "-v", "error", "-i", str(camera), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
            )
            assert len(decoded) == 640 * 360 * 3 * 45, len(decoded)
            assert len(set(decoded[0:200000:3])) > 64
            print("iPhone", mode, "verified 45 frames, signature, original and preview")
            phone.video()
        client.send("disconnect")
    finally:
        phone.hangup()
        phone.server.close()
        if client.process.poll() is None:
            client.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="BlitzRecorder phone ") as tmp:
        check(
            cli=Path(sys.argv[1]).resolve(),
            ffmpeg=shutil.which(sys.argv[2]) or sys.argv[2],
            root=Path(tmp).resolve(),
        )
