import base64
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def live_check(*, cli, ffmpeg):
    root = Path(__file__).resolve().parents[1]
    audio = subprocess.check_output(
        [
            ffmpeg,
            "-v",
            "error",
            "-i",
            root / ".build/speech/jfk.wav",
            "-ss",
            "4.4",
            "-t",
            "3",
            "-ar",
            "48000",
            "-ac",
            "2",
            "-f",
            "s16le",
            "-",
        ]
    )
    notes = cli.parent / "Notes" / ("blitznotes.exe" if os.name == "nt" else "blitznotes")
    with tempfile.TemporaryDirectory(prefix="Live notes ") as tmp:
        folder = Path(tmp)
        assert subprocess.run([notes, folder / "missing.gguf"], input=b"answer\nTest\n").returncode == 3
        take = folder / "take-live"
        take.mkdir()
        marker = take / ".blitzrecorder-recording"
        if os.name == "nt":
            import _winapi

            lock = _winapi.CreateFile(str(marker), 0x40000000, 4, 0, 1, 0x80, 0)
        else:
            marker.touch()
        program = subprocess.Popen(
            [cli, "--bridge"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            env=dict(os.environ, BR_TEST_BACKGROUND_FOLDER=str(folder / "Backgrounds")),
        )

        def call(action, **fields):
            message = dict(command="liveNotes", action=action, directory=str(take), **fields)
            program.stdin.write(json.dumps(message) + "\n")
            program.stdin.flush()
            result = json.loads(program.stdout.readline())
            assert result["ok"], result.get("error")
            state = result["payload"]
            assert not state.get("error"), (action, state["error"])
            return state

        def deliver(*, source, pcm, start):
            for index in range(0, len(pcm), 192000):
                packet = base64.b64encode(pcm[index : index + 192000]).decode()
                call("ingest", audio=[dict(start=start + index / 192000, source=source, pcm=packet)])

        def read():
            deadline = time.monotonic() + 120
            while time.monotonic() < deadline:
                state = call("read")
                if not state["pending"]:
                    return state["document"]
                time.sleep(0.1)
            raise TimeoutError("Live transcript did not finish.")

        try:
            assert call("start", language="en", listens=True)["document"]["recording"]
            deliver(source="systemAudio", pcm=bytes(192000) + audio + bytes(384000), start=0)
            call("mark", time=2.5)
            first = read()
            assert first["recording"] and first["lines"], first
            assert "country" in " ".join(line["text"] for line in first["lines"]).lower(), first
            assert all(line["source"] == "systemAudio" and line["end"] <= 6 for line in first["lines"])
            deliver(source="microphone", pcm=audio, start=6.75)
            call("end")
            doc = read()
            assert doc["recording"] is False
            assert doc["marks"][0]["time"] == 2.5 and doc["marks"][0]["title"], doc["marks"]
            assert doc["lines"][-1]["source"] == "microphone" and doc["lines"][-1]["start"] >= 6.75
            assert doc["lines"] == json.loads((take / "live-notes.json").read_text(encoding="utf-8"))["lines"]
            markdown = (take / "live-notes.md").read_text(encoding="utf-8")
            assert "You:" in markdown and "Call:" in markdown
            print("Live transcript, marked moment and final audio verified", markdown)
        finally:
            program.stdin.close()
            program.wait(timeout=15)
            if os.name == "nt":
                _winapi.CloseHandle(lock)


if __name__ == "__main__":
    live_check(cli=Path(sys.argv[1]).resolve(), ffmpeg=sys.argv[2])
