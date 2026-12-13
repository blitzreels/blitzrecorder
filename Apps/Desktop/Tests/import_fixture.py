import array
import math
import random
import subprocess
from pathlib import Path


def import_samples(*, folder, ffmpeg):
    folder = Path(folder)
    folder.mkdir(exist_ok=True, parents=True)
    sequence = random.Random(48729)
    pcm = array.array("h")
    for block in range(160):
        gain = sequence.uniform(0.07, 0.94) if sequence.random() < 0.72 else 0
        freq = sequence.randint(140, 760)
        pcm.extend(
            round(22000 * gain * math.sin(math.pi * index / 2400) * math.sin(2 * math.pi * index * freq / 48000))
            for index in range(2400)
        )
    for name, color, start, duration in (("Room A", "red", 0, 8), ("Room B", "blue", 0.75, 6), ("Silent", "lime", 0, 1)):
        video = f"color={color}:s=192x108:r=24:d={duration}"
        begin = int(start * 48000)
        audio = pcm[begin : begin + int(duration * 48000)]
        if name == "Room B":
            audio = array.array("h", (int(value * 0.66) for value in audio))
        audio_args = ["-f", "s16le", "-ar", "48000", "-ac", "1", "-i", "pipe:0", "-c:a", "aac"]
        subprocess.run(
            [str(ffmpeg), "-v", "error", "-y", "-f", "lavfi", "-i", video,
             *(audio_args if name != "Silent" else []), "-c:v", "libx264", "-pix_fmt", "yuv420p",
             str(folder / (name + ".mp4"))],
            input=audio.tobytes() if name != "Silent" else None, check=True
        )
