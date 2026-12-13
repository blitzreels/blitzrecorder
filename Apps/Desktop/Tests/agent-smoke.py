import base64
import json
import shutil
import subprocess
import sys
import tempfile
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
        assert "project_frame" in {tool["name"] for tool in results[1]["tools"]}
        assert json.loads(results[2]["content"][0]["text"])["total"] == 1
        assert json.loads(results[3]["content"][0]["text"])["sources"] == ["camera", "screen"]
        pictures = []
        for result in results[4:6]:
            image = result["content"][0]
            assert image["type"] == "image" and image["mimeType"] == "image/jpeg", image.get("text", "Invalid frame type")
            picture = base64.b64decode(image["data"], validate=True)
            assert picture.startswith(b"\xff\xd8") and len(picture) > 500
            pictures.append(picture)
        assert pictures[0] != pictures[1]
        assert results[6]["isError"], "Out-of-library request succeeded"
        print("Read-only MCP library, source frames and access checks passed")


if __name__ == "__main__":
    check(executable=Path(sys.argv[1]).resolve(), fixture=Path(sys.argv[2]))
