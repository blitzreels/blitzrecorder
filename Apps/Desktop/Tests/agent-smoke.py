import base64
import json
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def check(*, executable, fixture):
    with tempfile.TemporaryDirectory(prefix="BlitzRecorder MCP ") as tmp:
        folder = Path(tmp) / "Agent test"
        folder.mkdir()
        for name in ("screen.mp4", "camera.mp4"):
            shutil.copyfile(fixture / name, folder / name)
        (folder / "project.blitzrecorder.json").write_text(json.dumps({"id": "test", "title": "Test"}))
        requests = [
            ("initialize", {"protocolVersion": "2025-06-18"}),
            ("tools/list", {}),
            ("tools/call", {"name": "projects_list", "arguments": {}}),
            ("tools/call", {"name": "project_get", "arguments": {"projectId": "test"}}),
            *[
                (
                    "tools/call",
                    {
                        "name": "project_frame",
                        "arguments": {
                            "projectId": "test",
                            "source": source,
                            "timeSeconds": 1.0,
                        },
                    },
                )
                for source in ("screen", "camera")
            ],
            ("tools/call", {"name": "project_get", "arguments": {"projectId": ".."}}),
        ]
        lines = [
            json.dumps({"jsonrpc": "2.0", "id": index, "method": method, "params": params})
            for index, (method, params) in enumerate(requests)
        ]
        lines.insert(1, json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        process = subprocess.run(
            [executable, "--mcp", "--output", tmp],
            input="\n".join(lines) + "\n",
            text=True,
            encoding="utf-8",
            stdout=subprocess.PIPE,
            timeout=45,
            check=True,
        )
        replies = [json.loads(line) for line in process.stdout.splitlines()]
        assert [reply["id"] for reply in replies] == list(range(len(requests))), "Missing agent replies"
        results = [reply["result"] for reply in replies]
        assert results[0]["protocolVersion"] == "2025-06-18"
        assert {"project_frame", "live_notes", "live_transcript"} <= {tool["name"] for tool in results[1]["tools"]}
        assert json.loads(results[2]["content"][0]["text"])["total"] == 1
        assert json.loads(results[3]["content"][0]["text"])["sources"] == ["camera", "screen"]
        pictures = []
        for result in results[4:6]:
            image = result["content"][0]
            assert image["type"] == "image" and image["mimeType"] == "image/jpeg", image.get(
                "text", "Invalid frame type"
            )
            picture = base64.b64decode(image["data"], validate=True)
            assert picture.startswith(b"\xff\xd8") and len(picture) > 500
            pictures.append(picture)
        assert pictures[0] != pictures[1]
        assert results[6]["isError"], "Out-of-library request succeeded"
        assert "project_edit" not in {tool["name"] for tool in results[1]["tools"]}
        print("Read-only MCP library, source frames and access checks passed")
        assert "projects_export_as_is" not in {tool["name"] for tool in results[1]["tools"]}
        check_edits(executable=executable, fixture=fixture, folder=folder)
        check_exports(executable=executable, folder=folder)


def check_edits(*, executable, fixture, folder):
    project = folder / "project.blitzrecorder.json"
    original = project.read_bytes()
    shutil.copyfile(fixture / "audio.m4a", folder / "audio.m4a")
    media = {path: path.read_bytes() for path in folder.glob("*.m*")}

    def call(*, operations, revision=0, dry=False):
        args = {"projectId": "test", "baseRevision": revision, "dryRun": dry, "operations": operations}
        return "project_edit", args

    def request(calls):
        lines = [
            json.dumps(
                {
                    "jsonrpc": "2.0",
                    "id": index,
                    "method": "tools/call",
                    "params": {"name": name, "arguments": args},
                }
            )
            for index, (name, args) in enumerate(calls)
        ]
        output = subprocess.run(
            [executable, "--mcp", "--output", str(folder.parent), "--allow-edits"],
            input="\n".join(lines) + "\n",
            text=True,
            encoding="utf-8",
            stdout=subprocess.PIPE,
            timeout=60,
            check=True,
        )
        results = [json.loads(line)["result"] for line in output.stdout.splitlines()]
        assert len(results) == len(lines)
        return results

    def content(result):
        assert not result.get("isError"), result
        return json.loads(result["content"][0]["text"])

    inspect = ("project_get", {"projectId": "test"})
    edit = {"type": "cut_range", "startSeconds": 0.25, "endSeconds": 1.75}
    restore = {"type": "restore_range", "startSeconds": 0.5, "endSeconds": 1.25}
    before, tentative, silence, invalid = request(
        [
            inspect,
            call(operations=[edit, restore], dry=True),
            call(operations=[{"type": "remove_pauses", "thresholdDB": -45}], dry=True),
            call(operations=[edit, {"type": "restore_range", "startSeconds": -1, "endSeconds": 1}]),
        ]
    )
    assert 2.8 < content(before)["takeDurationSeconds"] < 3.2
    assert content(tentative)["cutCount"] == 2 and content(tentative)["editRevision"] == 0
    assert content(silence)["dryRun"]
    assert invalid["isError"] and project.read_bytes() == original
    saved, stale, current = request([call(operations=[edit, restore]), call(operations=[restore]), inspect])
    assert content(saved)["editRevision"] == 1 and content(saved)["removedSeconds"] == 0.75
    assert stale["isError"] and content(current)["editRevision"] == 1
    assert len(content(current)["cuts"]) == 2
    assert json.loads(project.read_bytes())["cuts"][1]["start"] == 1.25
    assert all(path.read_bytes() == data for path, data in media.items())
    print("MCP dry run, atomic edits, audio analysis, conflict detection and media preservation passed")


def check_exports(*, executable, folder):
    original = {file: file.read_bytes() for file in folder.iterdir() if file.is_file()}
    destination = folder.parent / "Finished files"
    destination.mkdir()
    existing = destination / "test.mp4"
    existing.write_bytes(b"Keep this")
    with subprocess.Popen(
        [executable, "--mcp", "--output", str(folder.parent), "--allow-exports", "--allow-edits"],
        text=True,
        encoding="utf-8",
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    ) as process:
        counter = 0

        def call(*, name, args, fails=False):
            nonlocal counter
            counter += 1
            query = {
                "jsonrpc": "2.0",
                "id": counter,
                "method": "tools/call",
                "params": {"name": name, "arguments": args},
            }
            print(json.dumps(query), file=process.stdin, flush=True)
            line = process.stdout.readline()
            assert line, f"Agent exited during {name}"
            response = json.loads(line)
            assert response["id"] == counter
            result = response["result"]
            assert bool(result.get("isError")) == fails, result
            if not fails:
                return json.loads(result["content"][0]["text"])

        try:
            export = "projects_export_as_is"
            call(
                name=export,
                args={"projectIds": ["test"], "outputDirectory": str(folder.parent.parent)},
                fails=True,
            )
            call(name="export_status", args={"jobId": "unknown"}, fails=True)
            job = call(name=export, args={"projectIds": ["test", "test"], "outputDirectory": str(destination)})
            assert job["projectCount"] == 1 and job["status"] == "queued", job
            deadline = time.monotonic() + 180
            while job["status"] in ("queued", "running"):
                assert time.monotonic() < deadline, job
                time.sleep(0.25)
                job = call(name="export_status", args={"jobId": job["jobID"]})
            assert job["status"] == "completed" and len(job["completed"]) == 1, job
            result = destination / "test-2.mp4"
            assert result.stat().st_size > 1000 and result.samefile(job["completed"][0]["path"])
            assert existing.read_bytes() == b"Keep this"
            assert not list(folder.parent.glob(".BlitzRecorder-Render-*"))
            assert original == {file: file.read_bytes() for file in folder.iterdir() if file.is_file()}
            check = folder.parent / "Check result"
            check.mkdir()
            shutil.copyfile(result, check / "screen.mp4")
            (check / "project.blitzrecorder.json").write_text(json.dumps({"id": "result", "title": "Result"}))
            details = call(name="project_get", args={"projectId": "result"})
            assert 2.15 < details["takeDurationSeconds"] < 2.4, details
            print("Agent rendered the edited timeline, preserved the originals and kept both file versions")
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
        assert process.returncode == 0


if __name__ == "__main__":
    check(executable=Path(sys.argv[1]).resolve(), fixture=Path(sys.argv[2]))
