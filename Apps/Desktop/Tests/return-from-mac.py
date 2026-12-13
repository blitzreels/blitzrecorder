import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def check_return(*, executable, source, recording):
    with tempfile.TemporaryDirectory(prefix="BlitzRecorder transfer ") as folder:
        take = Path(folder) / "take-from-mac"
        shutil.copytree(source / recording, take)
        project = take / "project.blitzrecorder.json"
        shutil.copyfile(source / "mac-project.blitzrecorder.json", project)
        original = project.read_bytes()

        def run(command):
            message = json.dumps(dict(command=command, directory=str(take)))
            result = json.loads(subprocess.check_output([executable], input=message + "\n", text=True))
            assert result["ok"], result.get("error")
            return result["payload"]

        opened = run("openTake")
        paths = opened["take"]
        for key in ["screenPath", "cameraPath", "microphonePath", "systemAudioPath"]:
            track = Path(paths[key])
            assert track.parent.samefile(take) and track.is_file(), paths
        assert opened["timeMap"]["removedDuration"] == 1
        assert abs(opened["timeMap"]["editedDuration"] - 2) < 0.1
        meta = run("desktopMetadata")
        assert meta["isMacProject"] and meta["scene"]["canvasWidth"] == 1920
        assert sorted(file["format"] for file in meta["exports"]) == ["m4v", "mov", "mp4", "mp4", "mp4"]
        assert meta["extras"]["exportRecipe"]["format"] == "m4v"
        assert meta["extras"]["exportRecipe"]["audioQuality"] == "studio"
        assert [part["transition"]["curve"] for part in meta["extras"]["segments"]] == ["quick", "easeInOut"]
        voice = meta["extras"]["voiceCleanup"]
        assert voice["isEnabled"] and voice["enhancesVoice"] and voice["strength"] == 0.65
        assert meta["captions"]["cues"][0]["text"] == "BlitzRecorder"
        assert not meta["captions"]["isEnabled"]
        settings = meta["extras"]
        assert settings["backdrop"] == "electric"
        assert settings["cameraGrades"]["camera"]["lut"]["lookID"] == "mono"
        assert "camera-2" not in settings["cameraGrades"]
        assert settings["textOverlays"][0]["text"] == "Test title"
        formats = settings["outputFormats"]
        assert formats["original"] == "YouTube 16:9"
        variants = {item["layout"]: item["extras"] for item in formats["versions"]}
        assert variants["Square 1:1"]["textOverlays"][0]["text"] == "Square title"
        portrait = variants["Shorts 9:16"]
        assert portrait["textOverlays"][0]["text"] == "Vertical title"
        panel = portrait["segments"][1]["layout"]
        assert abs(panel["screenCropAmount"]["x"] - 0.25) < 0.02
        assert abs(panel["secondCameraCropAmount"]["x"] - 0.25) < 0.02
        assert panel["cameraCropAmount"]["x"] == 0
        assert panel["screenEnabled"] and panel["cameraEnabled"] and panel["secondCameraEnabled"]
        assert panel["screenFrame"]["y"] < panel["cameraFrame"]["y"] < panel["secondCameraFrame"]["y"]
        assert panel["cameraAngle"] == 2 and panel["secondCameraAngle"] == 1
        assert settings["microphoneVolume"] == 0
        assert settings["music"]["volume"] == 0.6 and not settings["music"]["missing"]
        assert settings["audioRegions"] == [dict(source="Microphone", volume=0, start=1.6, end=2.1)]
        assert len(settings["zoomKeyframes"]) == 4
        zoom = next(row for row in settings["zoomKeyframes"] if row["time"] == 1.75)
        assert abs(zoom["position"]["x"] - 0.65) < 0.0001 and zoom["easing"] == "linear"
        assert [row["time"] for row in settings["segments"]] == [1.75, 2.45]
        assert settings["segments"][0]["layout"]["pauseMessage"] == "Be right back"
        pair = settings["segments"][1]["layout"]
        assert pair["cameraAngle"] == 2 and pair["secondCameraAngle"] == 1
        assert pair["secondCameraEnabled"] and pair["secondCameraFrame"]["x"] > 0.5
        assert (take / "camera-2.mp4").is_file()
        assert original == project.read_bytes()
        print(f"{source.name} project saved by the Mac app reopened with tracks and edits intact")


if __name__ == "__main__":
    for system, sample in [("Windows", "take-studio-smoke"), ("Linux", "take-sample")]:
        check_return(executable=sys.argv[1], source=Path(sys.argv[2]) / system, recording=sample)
