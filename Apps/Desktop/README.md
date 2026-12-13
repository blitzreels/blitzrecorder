# BlitzRecorder desktop ports

The Windows and Linux builds share the interface in `ui`, the Swift project bridge and the native audio processing code.
Studio is the recording workspace in BlitzRecorder.
The Mac app uses SwiftUI and AppKit.
Its layout and behavior are the reference for these ports.

## Start a recording

1. Open Studio. Pick a screen or window, a camera or both. Add microphones and switch on system audio if needed.
2. Select an aspect ratio, resolution and frame rate. Try the framing guide or the vertical safe zones under Guides.
3. Save a profile to reuse these settings. Choose a scene and press Record.
4. Switch scenes with 1 to 4. With a second camera connected, use 5 for both cameras and A to change angles.
5. Pause or resume from the recording controls. Stop opens the editor.

On Windows and X11, Ctrl Shift R stops a recording and Ctrl Alt H hides or restores the recording controls.
The app reports when a global shortcut is unavailable.
When capturing a window on Windows or X11, choose a new window from the controls or turn on Follow active window.
On Wayland, choose the source in the desktop portal. Reopen BlitzRecorder to pause a hidden recording.
See the [Linux guide](../LinuxStudio/README.md) for screen previews, shortcuts and portal requirements.

### iPhone Camera

Open the companion on your iPhone. Choose the phone over the local network or connect by USB and pair the devices.
If discovery is unavailable, enter the phone's local address. USB requires Apple mobile device support or usbmuxd.
Select the phone in Studio. Keep the companion open until the original recording finishes transferring.
BlitzRecorder checks the file and keeps the preview available if the transfer is interrupted.

### Call notes

Open the transcript and notes in the recording controls. Ctrl Shift M marks a moment.
Transcription runs locally. Reading text on the recorded screen requires separate permission in Settings.
Notes and marked moments are stored with the recording. Review them before sharing the project folder.
Install the optional local model in Transcription settings for draft notes and questions about the call.
Check its answers against the transcript. You can also save a speaker's voice on this device for later recognition.

## Library

On launch, BlitzRecorder checks for interrupted recordings and saves playable copies in Library.
Choose Open in editor to review a copy. The final seconds and any tracks with no complete frames can be missing.
Recovery keeps the original files in place. If there is no space for a copy, free disk space and reopen the app.

- Use Review folders to add other libraries. Removing a folder from the list leaves its projects in place.
- Choose Import videos and select the camera files from one shoot together.
  BlitzRecorder matches the sound, aligns each camera on the timeline and uses the strongest audio track.
  The editor shows two cameras while both are running. Change the angle or split the scene to change shots.
  Check sync flags a less certain match. Unrelated or silent files open as separate projects.
  The import creates local copies. Keep the originals in case you need to realign them or change source quality.
- Search by title or spoken words. Select a match in Transcript to play from that word.
- Open Files to see each original track. Open Exports to locate or share a rendered file.
- Ctrl click selects multiple projects. Shift click selects a range. Ctrl A selects the filtered list.
- Delete asks before moving whole projects to this library's BlitzRecorder Trash.
  Ctrl Z restores the last batch. Open Trash in the Library toolbar to restore individual projects after a restart.
  The folders stay on disk in `.BlitzRecorder-Trash` inside the recordings folder.
  Moving a project leaves shared links active. Use Shared to revoke a link separately.

## Edit, export and share

- Switch between Vertical, Landscape and Square above the canvas. Each keeps its own scenes and titles.
  Cuts, captions and the audio mix stay in sync. Two cameras can fill the canvas or sit alongside the screen.
- Press Space to play. Mark a selection with I and O. Delete or X cuts that time across all tracks.
- S or Ctrl B splits a scene. A layout change affects the selected segment. Track visibility applies to the whole timeline.
- Click a source label and press M or H to mute or hide it. With several cameras, number keys cut to a shot as you play.
- Select words or clips in the timeline. Shift click extends the selection. Ctrl click adds or removes individual items.
  Delete removes the selected intervals together. Ctrl Z brings them back in one step.
- Drag a title, caption or hidden area to move it. Drag the edges to change when it appears.
  Select an item and press S to split it at the playhead. Press Esc to clear the selection.
- Drag either video edge to trim or restore footage. Use Show removed to see the originals and Shift Delete to restore.
- J goes back three seconds, K pauses and L plays or speeds up. Use the up and down arrows to jump between clips.
- Select a clip after a split and choose Cut, Quick, Smooth or Glide in Layout. Replay starts just before that clip.
- Choose Pop out to let the person extend above the camera panel. In a stacked layout, drag Pop out height.
  Use Remove background in Camera for a full cutout. The original camera track still includes the room.
  These effects use [MediaPipe Selfie Segmentation](https://huggingface.co/onnx-community/mediapipe_selfie_segmentation)
  and [ONNX Runtime](https://github.com/microsoft/onnxruntime) locally. Their outlines can differ from Apple Vision.
- In Layout, hover over a canvas look to preview it. Selecting one changes spacing, corners and shadow for that segment.
  More backgrounds includes custom color, JPEG, PNG and WebP import and two levels of background blur.
  Gentle motion animates 27 gradient backgrounds on an eight-second loop that follows the edited timeline.
- Use the framing handles to move or resize layers. Alt bypasses snapping. Shift K adds a zoom point.
- Double-click a screen or camera in the preview to crop the source for this segment.
  Drag an edge to resize, drag inside to reposition, then choose Done. Each camera keeps its own crop.
- In Privacy, choose Scan video to look for email addresses, phone and card numbers, bank accounts and keys.
  The bundled OCR engine processes sampled screen frames locally and returns locations and categories.
  It uses an English text model and can miss brief, small or hard-to-read text.
  Select a match to review it. Hide adds a timed black box. Hide all groups the edits into one undo step.
- In Privacy, choose Black box or Blur and draw on a screen or camera. Drag a corner to resize the hidden area.
  It follows the original source through crops and zooms. I and O limit it to a selection.
- Use Cleanup to preview silence or retake removal before committing cuts. Ctrl Z and Ctrl Shift Z undo and redo.
- Audio includes range volume changes, microphone cleanup, Studio voice and background music.
  Compare Before and After in the editor. Exports use the processed microphone when cleanup is enabled.
- Transcription runs locally after recording by default. Change it in Settings → Transcription.
  Whisper Base is included. Select Medium, Large Turbo or Large and choose Download for a larger model.
  The app verifies the [Whisper model](https://huggingface.co/ggerganov/whisper.cpp) before installation.
  Downloading requires an internet connection. Once installed, recognition works offline.
  Removing a downloaded model keeps all previous transcripts.
  Automatic reads the microphone and system audio separately. Select either to limit it to that source.
  [Silero VAD](https://huggingface.co/ggml-org/whisper-vad) skips non-speech sections.
  Add comma-separated vocabulary hints for names and technical terms. The opening words suggest a title.
  Pick Automatic or 2 speakers for an interview. [WeSpeaker](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM)
  separates turns on each track locally. Short or overlapping speech can be assigned to the wrong person.
  Speaker features stay in the local transcript. Click a speaker name to rename or merge voices.
  Selecting a time jumps to the speaker. Regenerating a transcript keeps matching names.
  Choose Remember this voice to save a profile with up to 12 seconds of audio on this computer.
  Settings → Speakers lets you review voices from transcribed recordings, listen, rename and forget profiles.
  Suggestions need confirmation. Forgetting removes the saved profile and sample, keeping old transcripts intact.
  Generating a transcript keeps manual captions. Regenerate captions separately when you want to replace them.
- In Text, type a draft and choose Title, Caption or Lower third to preview it on the video.
  Add at playhead places it on the timeline. Change its timing, size, position, style or fade in Edit text.
  Open Captions to generate a transcript locally, edit captions and import or export subtitle files.
  Drag text on the paused preview or resize it by the square handles. Arrow keys move it by one pixel.
  Moving a title affects that title. Moving a caption changes the whole subtitle track.
- The editor saves changes locally. Export creates a new file and adds it to the recording's export history.
- Share sends the chosen exported video to the hosting service after sign-in. Editing and local export work offline.
- Agents shows the configuration for the local MCP tools. Access is limited to the configured library.
  Read only is the default. Choose Allow edits for a client that should be able to cut or restore footage.
  `project_edit` works on the original timeline in seconds. Use `dryRun` to preview changes.
  Pass the `editRevision` from `project_get` as `baseRevision` to guard against conflicting edits.
  Pause removal reads the local audio. Mistake removal requires a saved transcript.
  Reopen a project if another client saves edits while it is open.
  Choose Edit & export to also allow MP4 exports. For export access alone pass `--allow-exports` without `--allow-edits`.
  Use `projects_export_as_is` with `projectIds`, then call `export_status` with `jobId` on the same connection.
  Your desktop session must be running. Jobs use the saved edit and export settings in a private copy.
  Files go to the configured library or an existing subfolder selected through `outputDirectory`.
  Duplicate names get a number. This leaves library export history and original media intact.

## Move a project

Copy the whole recording folder, including its JSON files, audio, video, pointer track, imported music and Backgrounds.
The ports store imported images as JPEG. Supported project backgrounds include JPEG and PNG files saved with the project.
Choose an image again if an older project only references a background on the original device.
Keep a backup before editing on another platform.
Mac and the ports exchange scene changes, both camera angles, trim points, zoom, titles, audio edits and captions.
External music can require relinking.
A whole-canvas privacy mask blocks opening the portable project on Mac. A source mask can follow a layer across platforms.
Privacy effects apply to rendered video. The original source tracks still contain the covered material.
Share the rendered file when you need the edits to protect the underlying recording.

Open Layout → Color to choose a camera, then set its profile, apply a look or import a 3D .cube file.
Adjust exposure, contrast, saturation, warmth and tint independently on each angle.
Before previews the unprocessed recording. Export always uses the saved grade.
The project carries its look with it when moved to Mac, Windows or Linux.
The Windows GPU and Linux FFmpeg renderers use a 33-point color table calibrated against the Mac editor.
Regenerate the calibration, previews and test colors on Mac with `bash Apps/Desktop/Tools/generate-color-looks.sh`.

## Differences and checks

Device permissions, screen pickers and window frames follow the host system.
Voice only uses [RNNoise](https://github.com/xiph/rnnoise/releases/tag/v0.2) on Linux and Windows.
It processes each channel locally. It can sound different from Apple voice isolation and can leave other voices audible.
An extended Mac effect can require the Mac editor to reproduce the original output.
New recordings default to MOV. Select MOV, MP4 or M4V in Files & Quality or choose a format at export.
Choose H.264, HEVC or ProRes 422. ProRes requires MOV. You can export several aspect ratios in one operation.
Normal, High and Studio audio target 192, 256 and 320 kbps AAC.
Sharing the current edit creates an MP4 for the watch link without changing the saved export settings.

Sign in to BlitzReels in your browser to send a finished video or an editable project to your workspace.
Sending a project uploads original media, including parts you cut. Send a finished export to keep those parts private.
For projects with privacy masks, use a fresh rendered export. The sign-in uses Windows Credential Manager or the
Linux desktop keyring when available. Without a keyring the app keeps credentials in memory for this session.

The desktop CI run builds the Windows executable, installer and Linux packages.
It checks both Windows installations, exercises the Linux package under X11 and compares the two interfaces.
It decodes edited videos and opens the generated projects in the Mac app's native project loader and renderer.
It also compares the portable voice processor with the Mac implementation on the same input samples.
The Windows test can request a test window's pixels with PrintWindow on runners without an interactive capture surface.
That fallback is restricted to the test process. Physical cameras, audio hardware, graphics drivers and desktop portals
still need testing on target systems.
