import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

from phone_peer import Companion


def exercise(phone):
    phone.server.settimeout(45)
    phone.greet(requires_code=True)
    phone.accept("457821")
    done = threading.Event()

    def preview():
        while not done.is_set():
            try:
                phone.video()
            except OSError:
                return
            done.wait(0.06)

    worker = threading.Thread(target=preview, daemon=True)
    worker.start()
    phone.peer.settimeout(40)
    script = False
    focus = False
    prepared = False
    started = False
    try:
        while True:
            command = json.loads(phone.reader.readline())
            if "applySettings" in command:
                phone.settings = command["applySettings"]["_0"]
                focus |= phone.settings["focusMode"] == "manual"
            elif "updateStudioHUD" in command:
                value = command["updateStudioHUD"]["_0"]
                script |= value.get("teleprompterText") == "Read this on the iPhone."
            elif "prepare" in command:
                assert script and focus
                phone.take = command["prepare"]["_0"]["takeID"]
                phone.send("prepared", takeID=phone.take, deviceStartTime=50)
                prepared = True
            elif "start" in command:
                assert prepared and phone.take == command["start"]["_0"]["takeID"]
                phone.send("started", takeID=phone.take, deviceStartTime=57)
                started = True
            elif "stop" in command:
                assert started and command["stop"]["_0"]["takeID"] == phone.take
                break
            else:
                raise RuntimeError(list(command))
    finally:
        done.set()
        worker.join(timeout=3)
    phone.ready()
    while True:
        reply = json.loads(phone.reader.readline())
        if "requestTransfer" in reply:
            assert reply["requestTransfer"] == dict(takeID=phone.take, resumeOffset=0)
            break
        assert "updateStudioHUD" in reply
    phone.transfer(0)
    assert phone.read("transferAck") == dict(takeID=phone.take, receivedByteCount=len(phone.original))
    print("Paired, previewed, recorded and imported the full-resolution iPhone clip", flush=True)


def remove_profile(folder):
    deadline = time.monotonic() + 15
    while folder.exists():
        try:
            shutil.rmtree(folder)
        except OSError as error:
            if time.monotonic() >= deadline or getattr(error, "winerror", None) not in (2, 3, 5, 32, 145):
                raise
            time.sleep(0.25)


def check(*, program, fixture, root, ffmpeg):
    phone = Companion(root=root, ffmpeg=ffmpeg)
    windows = os.name == "nt"
    destination = root / "captures"
    destination.mkdir()
    links = dict(
        os.environ,
        BR_STUDIO_SMOKE="1",
        BR_TEST_BACKGROUND_FOLDER=str(root / "Backgrounds"),
        BR_PHONE_TEST_PORT=str(phone.port),
        BR_PHONE_OUTPUT=str(root),
        WEBVIEW2_USER_DATA_FOLDER=str(root / "Profile"),
    )
    for name in ["BR_CAPTURE_CHECK_PID", "BR_RECOVERY_CHECK", "BR_TRANSFER_PATH"]:
        links.pop(name, None)
    if windows:
        shutil.copytree(fixture, destination / "take-test")
        command = [program, "--output", destination]
    else:
        command = [program, "--smoke", fixture]
    process = subprocess.Popen(command, env=links)
    success = False
    try:
        exercise(phone)
        assert process.wait(timeout=55) == 0
        if windows:
            assert (destination / "studio-ready.txt").read_text() == "ready"
            take = next(destination.glob("*/iPhone/*.mov")).parent.parent
        else:
            take = root / "Phone"
        original = take / "iPhone" / (phone.take + ".mov")
        assert original.read_bytes() == phone.original
        for width, height, path in [
            (640, 360, take / "camera.mp4"),
            (320, 180, take / "iPhone" / (phone.take + "-preview.mp4")),
        ]:
            pixels = subprocess.check_output(
                [
                    ffmpeg,
                    "-v",
                    "error",
                    "-i",
                    str(path),
                    "-frames:v",
                    "1",
                    "-pix_fmt",
                    "rgb24",
                    "-f",
                    "rawvideo",
                    "-",
                ]
            )
            assert len(pixels) == width * height * 3 and len(set(pixels[1::3])) > 50
        transfer = os.getenv("BR_TRANSFER_PATH")
        if transfer:
            shutil.copytree(take, Path(transfer) / "Phone")
        success = True
    finally:
        if not success:
            time.sleep(0.2)
            for log in ["studio-check.txt", "studio-ready.txt"]:
                if (destination / log).exists():
                    print((destination / log).read_text(errors="replace")[-1400:])
        if process.poll() is None:
            process.kill()
            process.wait(timeout=10)
        phone.hangup()
        phone.server.close()
        if windows:
            output = Path(os.environ["RUNNER_TEMP"]) / "windows-interface"
            output.mkdir(exist_ok=True)
            for image in destination.glob("*.png"):
                shutil.copyfile(image, output / image.name)
            remove_profile(root / "Profile")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="BlitzRecorder phone UI ") as tmp:
        check(
            program=Path(sys.argv[1]).resolve(),
            fixture=Path(sys.argv[2]).resolve(),
            ffmpeg=shutil.which(sys.argv[3]) or sys.argv[3],
            root=Path(tmp).resolve(),
        )
