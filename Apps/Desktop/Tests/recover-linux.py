import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from types import SimpleNamespace


def main():
    sys.path.insert(0, os.getcwd())
    from recording_journal import RecordingJournal

    source = Path(sys.argv[1])
    with tempfile.TemporaryDirectory() as work:
        folder = Path(work) / "take-2026-01-01T10-30-10-abcdef01"
        folder.mkdir()
        for track in ("screen.mp4", "audio.m4a"):
            shutil.copyfile(source / track, folder / track)
        with (folder / "screen.mp4").open("ab") as file:
            file.write(b"\x00\x00\x02\x00moofsample")
        interrupted = SimpleNamespace(
            directory=folder, request={}, names=["screen.mp4"], audio=SimpleNamespace(files=[folder / "audio.m4a"])
        )
        RecordingJournal(interrupted).close(finished=False)
        subprocess.run(["./BlitzRecorder", "--smoke", folder], env={**os.environ, "BR_RECOVERY_CHECK": "1"}, check=True)


if __name__ == "__main__":
    main()
