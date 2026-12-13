import json
import math
import os
import re
import struct
import subprocess
import tempfile
from pathlib import Path

from media import FFMPEG, probe, run
from recording_journal import CURSOR, JOURNAL, RECEIPT, RECORDING, store

VIDEO = re.compile(r"(screen|camera(?:-[1-9][0-9]{0,4})?)\.mp4")
AUDIO = re.compile(r"(audio|system-audio|microphone-[1-9][0-9]{0,4})\.m4a")
TAKE = re.compile(r"take-\d{4}-\d\d-\d\dT\d\d-\d\d-\d\d-[\da-f]{8}")


def regular(file):
    return file.is_file() and not file.is_symlink()


def load(file):
    if not regular(file) or file.stat().st_size > 64 * 1024 * 1024:
        raise ValueError(f"{file.name} is missing or unreadable.")
    return json.loads(file.read_text())


def complete_movie(file):
    size = file.stat().st_size
    offset = last_media = 0
    fragmented = False
    initialized = False
    with file.open("rb") as source:
        while offset + 8 <= size:
            source.seek(offset)
            length, tag = struct.unpack(">I4s", source.read(8))
            minimum = 8
            if length == 1:
                if offset + 16 > size:
                    break
                length = struct.unpack(">Q", source.read(8))[0]
                minimum = 16
            elif not length:
                length = size - offset
            if length < minimum or offset + length > size:
                break
            offset += length
            initialized |= tag == b"moov"
            fragmented |= tag == b"moof"
            if tag == b"mdat" and length > minimum:
                last_media = offset
    if not initialized or not last_media:
        raise ValueError(f"{file.name} has no complete media.")
    return (last_media if fragmented and offset != size else offset), fragmented


def remux(*, file, target, scratch, length=None):
    if not regular(file):
        raise ValueError("Missing original")
    good, fragmented = complete_movie(file)
    source = file
    if good != file.stat().st_size:
        source = scratch / ("complete-" + file.name)
        with file.open("rb") as raw, source.open("wb") as saved:
            while good:
                block = raw.read(min(1024 * 1024, good))
                if not block:
                    raise ValueError("Incomplete source")
                saved.write(block)
                good -= len(block)
    audio = file.suffix == ".m4a"
    command = FFMPEG + ["-protocol_whitelist", "file", "-f", "mov"]
    if audio and fragmented:
        command += ["-itsoffset", str(-1024 / 48000)]
    command += ["-i", source, "-map", "0:a:0" if audio else "0:v:0", "-c", "copy", "-map_metadata", "-1"]
    if audio and length:
        command += ["-t", str(length), "-movie_timescale", "48000", "-use_editlist", "1"]
    try:
        run(command + [target])
        duration = float(probe(target)["format"]["duration"])
        if not math.isfinite(duration) or duration <= 0:
            raise ValueError("Invalid media length")
        return duration
    finally:
        if source != file:
            source.unlink(missing_ok=True)


def rebuild_video(*, folders, name, stage, scratch, joined):
    output = stage / name
    first = folders[0] / name
    if regular(first) and first.stat().st_ino == joined.get(name):
        return [remux(file=first, target=output, scratch=scratch)]
    parts = []
    times = []
    for i, folder in enumerate(folders):
        part = scratch / f"{i}-{name}"
        try:
            part_duration = remux(file=folder / name, target=part, scratch=scratch)
        except (ValueError, RuntimeError, FileNotFoundError):
            break
        parts.append(part)
        times.append(part_duration)
    if len(parts) == 1:
        parts[0].replace(output)
    elif parts:
        manifest = scratch / "parts.txt"
        manifest.write_text("".join(f"file '{part.name}'\n" for part in parts))
        run(
            FFMPEG
            + ["-protocol_whitelist", "file", "-f", "concat", "-safe", "1", "-i", manifest, "-c", "copy", output]
        )
        probe(output)
    return times


def cursor_samples(folder):
    saved = folder / "cursor-track.json"
    if regular(saved):
        yield from load(saved).get("samples", [])
    elif regular(folder / CURSOR):
        with (folder / CURSOR).open() as log:
            for line in log:
                try:
                    yield from json.loads(line)
                except json.JSONDecodeError:
                    break


def rebuild_cursor(*, folders, times, stage):
    samples = []
    offset = 0
    for i, (folder, length) in enumerate(zip(folders, times)):
        for sample in cursor_samples(folder):
            if "segment" in sample and not i:
                store(path=stage / "cursor-track.json", value=load(folder / "cursor-track.json"))
                return
            t = float(sample["time"])
            if 0 <= t <= length:
                samples.append(dict(sample, time=t + offset, segment=i))
        offset += length
    if samples:
        store(path=stage / "cursor-track.json", value={"version": 2, "samples": samples})


def recover_take(*, folder, state, finalize):
    token = state["id"]
    if state["version"] != 1 or not re.fullmatch(r"[a-f0-9]{32}", token):
        raise ValueError("Unsupported recording journal.")
    target = folder.with_name(folder.name + "-recovered-" + token[:8])
    if target.exists() or target.is_symlink():
        if target.is_symlink() or load(target / RECEIPT).get("id") != token:
            raise ValueError("The recovery destination already exists.")
        return dict(directory=str(target), notes=[])
    if not state["parts"] or state["parts"][0] != ".":
        raise ValueError("Recording journal has no first segment.")
    folders = [folder]
    for part in state["parts"][1:]:
        if not TAKE.fullmatch(part) or (folder / part).is_symlink() or (folder / part) in folders:
            raise ValueError("Invalid recording segment.")
        folders.append(folder / part)
    if not all(VIDEO.fullmatch(f) for f in state["videos"]) or not all(AUDIO.fullmatch(f) for f in state["audio"]):
        raise ValueError("Unexpected source name.")
    notes = []
    with tempfile.TemporaryDirectory(dir=folder.parent, prefix=".recovering-") as work:
        scratch = Path(work)
        stage = scratch / "project"
        stage.mkdir()
        times = []
        for name in state["videos"]:
            kept = rebuild_video(folders=folders, name=name, stage=stage, scratch=scratch, joined=state["joined"])
            if not kept:
                notes.append(f"{name} could not be recovered.")
            elif len(kept) < len(folders) and name not in state["joined"]:
                notes.append(f"{name} ends before the last segment.")
            if name in ("screen.mp4", "camera.mp4") and sum(kept) > sum(times):
                times = kept
        if not times:
            raise ValueError("No complete video frames were found.")
        length = sum(times)
        for name in state["audio"]:
            try:
                remux(file=folder / name, target=stage / name, scratch=scratch, length=length)
            except (RuntimeError, ValueError, FileNotFoundError):
                (stage / name).unlink(missing_ok=True)
                notes.append(f"{name} could not be recovered.")
        try:
            rebuild_cursor(folders=folders, times=times, stage=stage)
        except (OSError, ValueError, KeyError, TypeError):
            notes.append("The pointer track was incomplete.")
        extras = state.get("extras", {})
        extras["segments"] = [s for s in extras.get("segments", []) if 0 <= s["time"] < length]
        finalize(directory=stage, scene=state.get("scene"), extras=extras)
        store(path=stage / RECEIPT, value=dict(id=token, source=folder.name))
        stage.rename(target)
    return dict(directory=str(target), notes=notes)


def recover_recordings(*, root, finalize):
    import fcntl

    results = []
    for folder in sorted(root.glob("take-*")):
        lock = folder / RECORDING
        if (
            not TAKE.fullmatch(folder.name)
            or folder.is_symlink()
            or not regular(lock)
            or (folder / RECEIPT).exists()
            or not regular(folder / JOURNAL)
        ):
            continue
        try:
            with os.fdopen(os.open(lock, os.O_RDONLY | os.O_NOFOLLOW), "rb") as owner:
                try:
                    fcntl.flock(owner, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    continue
                if not regular(lock) or (folder / RECEIPT).exists():
                    continue
                item = recover_take(folder=folder, state=load(folder / JOURNAL), finalize=finalize)
                store(path=folder / RECEIPT, value=dict(recovered=Path(item["directory"]).name))
                results.append(item)
        except (
            KeyError,
            TypeError,
            AttributeError,
            ValueError,
            OSError,
            RuntimeError,
            subprocess.SubprocessError,
        ) as error:
            results.append(dict(directory=str(folder), error=str(error)[:350]))
    return dict(items=results)
