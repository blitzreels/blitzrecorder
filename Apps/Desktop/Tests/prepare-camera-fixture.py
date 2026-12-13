import json
import shutil
import sys
from pathlib import Path


def add_angle(*, recording, camera):
    track = recording / "camera-2.mp4"
    if not track.exists():
        shutil.copyfile(camera, track)
    project = recording / "project.blitzrecorder.json"
    manifest = json.loads(project.read_text(encoding="utf-8"))
    roles = {source["role"] for source in manifest["sources"]}
    for role, name in (("camera-2", track.name), ("systemAudio", "system-audio.m4a")):
        if role not in roles and (recording / name).is_file():
            manifest["sources"].append({"role": role, "path": name})
    project.write_text(json.dumps(manifest), encoding="utf-8")


if __name__ == "__main__":
    add_angle(recording=Path(sys.argv[1]), camera=Path(sys.argv[2]))
