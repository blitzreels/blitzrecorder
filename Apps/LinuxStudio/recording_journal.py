import json
import os
import tempfile
import uuid
from pathlib import Path

RECORDING = ".blitzrecorder-recording"
JOURNAL = ".blitzrecorder-journal.json"
CURSOR = ".blitzrecorder-cursor.jsonl"
RECEIPT = ".blitzrecorder-recovered.json"


def store(*, path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
        try:
            json.dump(value, file, allow_nan=False, separators=(",", ":"))
            file.flush()
            os.fsync(file.fileno())
            os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)


class RecordingJournal:
    def __init__(self, capture):
        import fcntl

        self.directory = capture.directory
        self.lock = (self.directory / RECORDING).open("xb")
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.state = {
                "version": 1,
                "id": uuid.uuid4().hex,
                "scene": capture.request.get("scene"),
                "extras": capture.request.setdefault("extras", {}),
                "videos": capture.names,
                "audio": [file.name for file in capture.audio.files] if capture.audio else [],
                "parts": ["."],
                "joined": {},
            }
            self.save()
        except BaseException:
            self.close(finished=True)
            raise

    def save(self):
        store(path=self.directory / JOURNAL, value=self.state)

    def resumed(self, directory):
        self.state["parts"].append(directory.name)
        self.save()

    def publishing(self, files):
        self.state["joined"].update({file.name: file.stat().st_ino for file in files})
        self.save()

    def close(self, *, finished):
        try:
            if finished:
                (self.directory / RECORDING).unlink(missing_ok=True)
                (self.directory / JOURNAL).unlink(missing_ok=True)
                (self.directory / CURSOR).unlink(missing_ok=True)
        finally:
            self.lock.close()
