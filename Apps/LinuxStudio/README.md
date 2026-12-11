# BlitzRecorder for Linux

Experimental Ubuntu 24.04 x86-64 build.
Extract the tarball and run these commands inside the extracted folder.

```sh
sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-webkit2-4.1 ffmpeg pulseaudio-utils xdg-utils
./studio.py
```

Record the full X11 desktop.
Minimize Studio while recording to keep it out of the picture.
The camera uses `/dev/video0`.
Audio uses the default PulseAudio or PipeWire Pulse microphone and output monitor.
Disable unavailable inputs before recording.
Wayland sessions support editing existing takes only.

The library defaults to `~/Videos/BlitzRecorder`.
Use `./studio.py --output /path/to/library` to open another library.
For local transcription, install whisper-cli and set `WHISPER_MODEL` to a local model file.

MP4 export uses CPU H.264 at 24, 30 or 60 FPS with AAC when audio is available.
A successful export replaces the take's previous `export.mp4`.
Export uses the saved layout, rounded corners, shadows and any enabled click zooms from a cursor track.
Linux capture does not yet record cursor clicks. Capture preview uses a fixed camera inset.
Keep a backup when trying existing projects.

From source, run `./build.sh` with Swift installed.
Run `./.build/BlitzRecorder-Linux/studio.py` to launch the staged app.
