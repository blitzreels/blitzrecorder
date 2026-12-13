"use strict";

let liveMonitor = null;

function monitorRecording() {
  return enabledPreview() && preferredControls() === "window";
}

function recordingClock() {
  const title = timecode(recordedSeconds);
  for (const id of ["elapsed", "studioTime", "navTime"]) if ($(id)) $(id).textContent = title;
  if ($("studioRecording")) {
    $("studioRecording").classList.toggle("paused", paused);
    $("studioPhase").textContent = paused ? "Paused" : "Recording";
  }
  document.body.classList.toggle("recordingPaused", recording && paused);
}

function showStudioRecording() {
  document.body.classList.toggle("recordingNow", recording);
  const label = $("new");
  if (!recording) {
    liveMonitor = null;
    document.body.classList.remove("recordingPaused");
    label.innerHTML = icon("camera") + "Studio";
    $("studioRecording")?.remove();
    $("recordingBadge")?.remove();
    return;
  }
  label.innerHTML = icon("camera") + '<span id="navTime"></span>';
  const bar = document.querySelector(".captureConfig");
  bar?.querySelector(".warning")?.remove();
  bar?.insertAdjacentHTML(
    "beforeend",
    `<div class="row" id="studioRecording">
    <i class="liveDot"></i><strong id="studioTime"></strong><span id="studioPhase"></span></div>`,
  );
  $("stage").insertAdjacentHTML("beforeend", `<div id="recordingBadge" hidden>${icon("pause")}Paused</div>`);
  recordingClock();
}

function showMonitorFrame(data) {
  if (!recording || paused || !liveMonitor?.enabled || page() !== "capture" || liveMode !== "window") return;
  const frame = $("frame");
  frame.onload = null;
  frame.src = data.dataUrl;
  frame.hidden = false;
  $("placeholder").replaceChildren();
  $("placement").hidden = true;
  liveMonitor.ready = true;
}

function monitorFailed() {
  if (!recording || !liveMonitor?.enabled || paused) return;
  liveMonitor.enabled = false;
  placeholder({
    glyph: "record",
    title: "Recording",
    detail: "Live preview unavailable. Your video is still recording.",
  });
}

async function refreshRecordingPreview() {
  const monitor = liveMonitor;
  if (!monitor || !recording) return;
  recordingClock();
  const choice = monitor.layout;
  const show = monitor.available && liveMode === "window" && !paused && !choice.pauseMessage;
  monitor.enabled = show;
  if ($("recordingBadge")) $("recordingBadge").hidden = !paused || $("frame").hidden;
  if (choice.pauseMessage && !paused) {
    placeholder({ glyph: "pause", title: choice.pauseMessage });
  } else if (paused && $("frame").hidden) {
    placeholder({ glyph: "pause", title: "Paused", detail: "Resume to continue this recording." });
  } else if (!paused && !show) {
    placeholder({
      glyph: "record",
      title: "Recording",
      detail: describe({
        screenPath: capture.screen,
        cameraPath: capture.camera,
        microphonePath: capture.mic,
        systemAudioPath: capture.systemAudio,
      }),
    });
  } else if (show && $("frame").hidden) {
    placeholder({ glyph: "record", title: "Recording" });
  }
  if (!monitor.available) return;
  const revision = ++monitor.revision;
  const update = {
    cmd: "monitorRecording",
    enabled: show,
    scene: { ...edit.scene, ...extractLayout(choice) },
    extras: { ...edit.extras, segments: [], ...choice },
  };
  monitor.pending = monitor.pending.then(async () => {
    if (liveMonitor !== monitor || revision !== monitor.revision) return;
    try {
      await native(update);
    } catch {
      if (revision === monitor.revision) monitorFailed();
    }
  });
  await monitor.pending;
}

function beginRecordingPreview({ available, layout }) {
  liveMonitor = { available, layout, enabled: false, ready: false, revision: 0, pending: Promise.resolve() };
  showStudioRecording();
  refreshRecordingPreview().catch(monitorFailed);
}

async function recordScene({ layout, transition }) {
  const change = await native({ cmd: "switchScene", layout, transition });
  if (liveMonitor) {
    liveMonitor.layout = layout;
    await refreshRecordingPreview();
  }
  return change;
}
