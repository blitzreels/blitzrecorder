let liveMode = "window";
let lastShownControls = "discreet";
let changingControls = false;

function recordingModes() {
  const values = init.floatingControls
    ? [
        { id: "large", label: "Large" },
        { id: "discreet", label: "Discreet" },
      ]
    : [];
  return [...values, { id: "hidden", label: "Hidden" }, { id: "window", label: "In window" }];
}

function preferredControls() {
  if (
    page() === "capture" &&
    capture?.screen === "portal" &&
    !capture.portalWindow &&
    !prefs.includesRecorderUI
  )
    return "hidden";
  const stored =
    prefs.recordingControls ?? (prefs.minimize === false ? "window" : prefs.minimize ? "hidden" : "");
  return recordingModes().some(({ id }) => id === stored)
    ? stored
    : init.floatingControls
      ? "discreet"
      : "hidden";
}

function recordingDock() {
  const microphone = capture.mic
    ? `<span id="meter" role="meter" aria-valuemin="0" aria-valuemax="100" aria-label="Microphone level" aria-valuenow="0" title="Microphone level"><i></i></span>`
    : "";
  const angle =
    cameraChoices().length > 1
      ? `<button id="switchAngle" class="icon" title="Switch camera angle" aria-label="Switch camera angle">${angles().cameraAngle}</button>`
      : "";
  const silent = capture.systemAudio
    ? ""
    : `<span class="skippedAudio" title="System audio is off" aria-label="System audio is off">${icon("muted")}</span>`;
  return `<div class="recordingPanel">
    <div class="liveRow row">
      <div id="moveControls" class="row grow"><span class="grip"></span><span class="liveDot"></span>
        <strong id="elapsed">${timecode(recordedSeconds)}</strong>${microphone}${angle ? "" : silent}
      </div>
      ${angle}${windowWatch ? tool({ id: "chooseWindow", glyph: "window", label: "Change the recorded window" }) : ""}${tool({ id: "markMoment", glyph: "mark", label: "Mark this moment (Ctrl+Shift+M)" })}
      ${tool({ id: "showLiveNotes", glyph: "notes", label: "Show or hide live notes (Ctrl+Alt+N)" })}
      ${tool({ id: "pause", glyph: "pause", label: "Pause recording" })}
      ${init.floatingControls ? tool({ id: "toggleControls", glyph: "focus", label: "Expand recording controls" }) : ""}
      ${tool({ id: "hideControls", glyph: "hideControls", label: "Hide recording controls" })}
      <button class="record stop" id="stop" aria-label="Stop recording" title="Stop recording"><i></i><span>Stop</span></button>
    </div>
    <div id="scenes">${sceneChoices(true)}</div>
    ${windowWatch ? '<div id="windowNotice" role="status" hidden></div><div id="recordingWindows" hidden></div>' : ""}
    <div id="livePanel" hidden></div>
  </div>`;
}

function updateMicrophone(peak) {
  const meter = $("meter");
  if (!meter) return;
  const level =
    paused || !peak
      ? 0
      : Math.round(clamp({ value: 1 + (20 * Math.log10(peak)) / 54, min: 0, max: 1 }) * 100);
  meter.setAttribute("aria-valuenow", level);
  meter.firstElementChild.style.width = level + "%";
}

function showPauseState() {
  const button = $("pause");
  const label = paused ? "Resume recording" : "Pause recording";
  button.innerHTML = icon(paused ? "play" : "pause");
  button.title = label;
  button.setAttribute("aria-label", label);
  $("moveControls").classList.toggle("paused", paused);
  if (paused) {
    updateMicrophone(0);
    if (windowWatch) windowWatch.pending = windowWatch.suggestion = null;
  }
  updateWindowMenu();
  if ($("markMoment")) $("markMoment").disabled = paused;
  if ($("panelMark")) $("panelMark").disabled = paused;
}

function showControlsInPage(mode) {
  liveMode = mode;
  updateNotesPanel();
  const floating = ["large", "discreet"].includes(mode);
  if (floating) document.body.dataset.hud = mode;
  else delete document.body.dataset.hud;
  if (!recording || !$("moveControls")) return;
  if (mode !== "hidden") lastShownControls = mode;
  updateWindowMenu();
  $("moveControls").title = floating ? "Drag to move recording controls" : "Recording time";
  const expand = $("toggleControls");
  if (expand) {
    const large = mode === "large";
    expand.title = large ? "Shrink recording controls" : "Expand recording controls";
    expand.setAttribute("aria-label", expand.title);
    expand.innerHTML = icon(large ? "shrink" : "focus");
  }
}

let controlsSizeCheck;
function checkControlsSize(bounds) {
  clearTimeout(controlsSizeCheck);
  if (!windowsHost || !bounds?.width || !bounds?.height) return;
  controlsSizeCheck = setTimeout(() => {
    if (!document.body.dataset.hud || !recording) return;
    const scale = window.devicePixelRatio || 1;
    if (
      Math.abs(innerWidth * scale - bounds.width) <= scale &&
      Math.abs(innerHeight * scale - bounds.height) <= scale
    )
      return;
    native({
      cmd: "refreshRecordingControls",
      viewport: innerWidth + "x" + innerHeight + " at " + scale,
    }).catch(failure);
  }, 350);
}

async function changeControls({ mode, remember = true }) {
  if (!recording || changingControls) return;
  changingControls = true;
  try {
    const bounds = await native({
      cmd: "recordingControls",
      mode: nativeRecordingMode(mode),
    });
    if (!recording) return;
    showControlsInPage(mode);
    checkControlsSize(bounds);
    await refreshRecordingPreview();
    if (remember) {
      prefs.recordingControls = mode;
      storePrefs();
    }
  } finally {
    changingControls = false;
  }
}

function toggleHiddenControls() {
  return changeControls({ mode: liveMode === "hidden" ? lastShownControls : "hidden" });
}

function bindRecordingControls() {
  const initial = preferredControls();
  lastShownControls = init.floatingControls ? "discreet" : "window";
  showControlsInPage(initial === "hidden" ? "hidden" : "window");
  showPauseState();
  if ($("toggleControls"))
    click({
      id: "toggleControls",
      run: () => changeControls({ mode: liveMode === "large" ? "discreet" : "large" }),
    });
  if (windowWatch) click({ id: "chooseWindow", run: toggleRecordingWindows });
  click({ id: "markMoment", run: markLiveMoment });
  click({ id: "showLiveNotes", run: toggleCallNotes });
  click({ id: "hideControls", run: () => changeControls({ mode: "hidden" }) });
  $("moveControls").onpointerdown = (event) => {
    if (!document.body.dataset.hud || event.button !== 0) return;
    event.preventDefault();
    native({ cmd: "dragRecordingControls" }).catch(failure);
  };
  if (initial === "discreet" || initial === "large")
    changeControls({ mode: initial, remember: false }).catch(failure);
}
