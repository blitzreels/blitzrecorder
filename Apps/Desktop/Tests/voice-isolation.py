import hashlib
import subprocess
import sys
import wave
from array import array
from math import sqrt
from pathlib import Path
from random import Random
from tempfile import TemporaryDirectory


def samples(raw):
    result = array("h")
    result.frombytes(raw)
    return result


def power(values):
    return sum(value * value for value in values)


def correlation(*, clean, reference, lag):
    indices = range(50000, len(reference) - 1000, 7)
    a = [clean[i + lag] for i in indices]
    b = [reference[i] for i in indices]
    return sum(x * y for x, y in zip(a, b)) / sqrt(power(a) * power(b))


def check(*, executable, speech, ffmpeg):
    raw = subprocess.check_output(
        [ffmpeg, "-v", "error", "-i", speech, "-ac", "1", "-ar", "48000", "-t", "4", "-f", "s16le", "-"]
    )
    phrase = samples(raw)
    assert len(phrase) == 192000
    left = [0] * 48000 + phrase.tolist() + phrase[16000:16137].tolist()
    right = [0] * 55331 + left[48000:-7331]
    rng = Random(82)
    noisy = array(
        "h",
        (
            max(-32768, min(32767, signal + rng.randint(-160, 160)))
            for frame in zip(left, right)
            for signal in frame
        ),
    )
    with TemporaryDirectory(prefix="BlitzRecorder Voice ") as directory:
        root = Path(directory)
        original = root / "original.wav"
        with wave.open(str(original), "wb") as stream:
            stream.setparams((2, 2, 48000, 0, "NONE", "not compressed"))
            stream.writeframes(noisy.tobytes())
        digest = hashlib.sha256(original.read_bytes()).digest()
        for polish in ("0", "1"):
            output = root / f"clean-{polish}.wav"
            progress = subprocess.check_output(
                [executable, original, output, ".9", polish, polish, "voiceIsolation"], text=True
            )
            steps = list(map(float, progress.split()))
            assert steps[0] == 0 and steps[-1] == 1 and sorted(steps) == steps, steps
            with wave.open(str(output), "rb") as stream:
                assert stream.getparams()[:4] == (2, 2, 48000, len(left))
                cleaned = samples(stream.readframes(len(left)))
            assert len(cleaned) == len(noisy) and any(cleaned[-274:])
            if polish == "0":
                ratio = sqrt(power(cleaned[48000:86000]) / power(noisy[48000:86000]))
                print(f"Background RMS {ratio:.4f} of source")
                assert ratio < 0.3
                for channel, reference in enumerate((left, right)):
                    levels = {
                        lag: correlation(clean=cleaned[channel::2], reference=reference, lag=lag)
                        for lag in (-960, -480, -48, 0, 48, 480, 960)
                    }
                    print(f"Channel {channel + 1} speech correlation {levels[0]:.4f}")
                    assert levels[0] > 0.8 and max(levels, key=levels.get) == 0, levels
            assert hashlib.sha256(original.read_bytes()).digest() == digest
        assert subprocess.run([executable, original, root / "unknown.wav", ".9", "0", "0", "unknown"]).returncode
        assert len(list(root.iterdir())) == 3


if __name__ == "__main__":
    check(executable=Path(sys.argv[1]).resolve(), speech=Path(sys.argv[2]).resolve(), ffmpeg=sys.argv[3])
