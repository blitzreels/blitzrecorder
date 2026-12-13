import json
import math
import shutil
import subprocess
import sys
import wave
from pathlib import Path


def check(*, runtime, folder, ffmpeg, bridge):
    folder.mkdir(exist_ok=True, parents=True)
    clip = Path(__file__).parent.parent / ".build/speech/jfk.wav"
    shutil.copyfile(folder.parent / "screen.mp4", folder / "screen.mp4")
    wav = folder / "speech.wav"
    with wave.open(str(wav), "wb") as target:
        target.setparams((1, 2, 16000, 0, "NONE", ""))
        for rate in [16000, 22600, 16000]:
            data = subprocess.check_output(
                [
                    ffmpeg, "-v", "error", "-i", str(clip), "-af", f"asetrate={rate},aresample=16000",
                    "-t", "4", "-ac", "1", "-f", "s16le", "-",
                ]
            )
            assert len(data) == 128000
            target.writeframes(data + bytes(32000))
    subprocess.run(
        [ffmpeg, "-v", "error", "-y", "-i", str(wav), "-ar", "48000", "-b:a", "128k", str(folder / "audio.m4a")],
        check=True,
    )
    activity = folder / "speech.vad"
    activity.write_text("0 400\n500 900\n1000 1400\n")
    voices = folder / "speech.voices"
    binary = "speaker.exe" if sys.platform == "win32" else "speaker"
    subprocess.run(
        [runtime / binary, wav, activity, voices, runtime / "wespeaker.onnx"],
        check=True,
        timeout=120,
    )
    vectors = [item["embedding"] for item in json.loads(voices.read_text())]
    assert len(vectors) == 6
    for vector in vectors:
        assert len(vector) == 256 and math.isclose(sum(x * x for x in vector), 1, abs_tol=0.0001)
    for expected, repeated in zip(vectors[:2], vectors[-2:]):
        assert sum(x * y for x, y in zip(expected, repeated)) > 0.999
    phrases = [
        "And so my fellow Americans",
        "And so my fellow Americans ask not what your country",
        "And so my fellow Americans",
    ]
    doc = {"transcription": [
        {"text": text, "offsets": {"from": 5000 * i + 200, "to": 5000 * i + 3900}}
        for i, text in enumerate(phrases)
    ]}
    (folder / "speech.json").write_text(json.dumps(doc), encoding="utf-8")
    (folder / "project.blitzrecorder.json").write_text(json.dumps(dict(
        version=1, title="Voice test", sources=[dict(role="screen", path="screen.mp4"),
                                              dict(role="microphone", path="audio.m4a")],
    )), encoding="utf-8")
    command = dict(command="importWhisperJson",directory=str(folder.absolute()),duration=15,
                   audioSource="microphone",speakerCount="two",whisperJsonPath=str((folder / "speech.json").absolute()),
                   voicePath=str(voices.absolute()))
    subprocess.run([bridge, "--bridge"], input=(json.dumps(command) + "\n").encode(), stdout=subprocess.PIPE,
                   check=True, timeout=30)
    transcript = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert [turn["speakerID"] for turn in transcript["segments"]] == ["Speaker 1", "Speaker 2", "Speaker 1"]
    wav.unlink()
    print("Verified local speaker model and repeated turns in a shared audio track")


if __name__ == "__main__":
    check(runtime=Path(sys.argv[1]).absolute(), folder=Path(sys.argv[2]), ffmpeg=sys.argv[3], bridge=Path(sys.argv[4]).absolute())
