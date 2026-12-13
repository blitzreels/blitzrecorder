# BlitzRecorder for Linux

Ubuntu 24.04 x86-64 beta.

Install the Debian package with `sudo apt install ./BlitzRecorder-Linux.deb`.
Open BlitzRecorder from the application menu or run `blitzrecorder`.

For the portable archive, extract it, install the runtime dependencies and launch the app.

```sh
sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-webkit2-4.1 ffmpeg pulseaudio-utils xdg-utils \
  python3-xlib x11-xserver-utils libxcomposite1 libxrender1 libxext6 ca-certificates libcurl4t64 libssl3t64 libxml2 \
  gstreamer1.0-tools gstreamer1.0-plugins-good gstreamer1.0-pipewire xdg-desktop-portal
./BlitzRecorder
```

## Recordings

- New recordings go in `~/Videos/BlitzRecorder`. Change the location in Settings or use `--output /path/to/library`.
- Import video copies the selected video into a new project with separate video and audio tracks.
- Open Studio or press Ctrl N. Pick a screen or window, select an area if needed, then choose cameras and microphones.
- See the [desktop guide](../Desktop/README.md) for recording profiles, shortcuts, editing and moving projects.
- On X11, XComposite keeps BlitzRecorder out of display previews and saved recordings by default.
  To record a tutorial about BlitzRecorder, choose Show BlitzRecorder in the App menu.
  Ctrl Shift R stops recording and Ctrl Alt H toggles the floating controls when those shortcuts are available.
- On Wayland, choose a screen or window in the desktop portal. A working PipeWire and ScreenCast portal are required.
  A shared window can show a live preview. For a whole display, the app steps out of the picture and shows a snapshot.
  Choose Refresh for a new snapshot. The recording uses the live stream.
  By default the window hides while recording the display. Open BlitzRecorder again to pause, resume or stop.
  On desktops with a GlobalShortcuts portal, enable recording shortcuts and approve the bindings when prompted.
  Use the portal to change sources. Follow active window requires X11.
- Pause leaves the paused interval out of the recording. Stop joins the video parts and opens the editor.
- Multiple cameras produce separate video tracks. Two or more microphones save a mix and each original track.
  Camera settings show the available V4L2 controls for the selected device.
- On X11, the screen file and pointer track are separate. Keep cursor-track.json alongside the screen video.
  Motion controls let you smooth movement, highlight clicks, change pointer size and color, and zoom on clicks.
  Wayland recordings use the cursor from the desktop portal and support manual zooms.

## Editing

- In Motion, choose a zoom strength or add a zoom at the playhead. Smart camera moves the inset away from zoom targets.
- Press Space to play, drag a range or mark it with I and O, then press Delete or X to cut.
- Press S to split at the playhead. Pick a layout to change that segment. Track visibility applies across the recording.
- Use Ctrl Z and Ctrl Shift Z for undo and redo. Changes save locally.
- Both packages include whisper.cpp and the multilingual base model. Set WHISPER_MODEL to override the bundled model.
- Export H.264 or HEVC in MOV, MP4 or M4V, or choose ProRes 422 in MOV. The recording keeps earlier exports.
- Keep a copy of existing Mac projects. Some effects and app-specific settings do not transfer between platforms.
  Privacy masks cover the exported video. Original recordings still contain the masked content.

## Build

Install Swift, CMake, Node.js with npm, C and C++ compilers, libssl-dev, libxcomposite-dev, libxrender-dev, libxext-dev, frei0r-plugins-dev and dpkg-dev.
Packaging checks pinned downloads of the speech, OCR and portrait models, whisper.cpp, tesseract-wasm and ONNX Runtime.
Camera cutouts require the frei0r filter in FFmpeg. Ubuntu's FFmpeg package includes it.
Run `./build.sh` to generate both packages in `.build`.
Use `./.build/BlitzRecorder-Linux/BlitzRecorder` to launch the staged build.
