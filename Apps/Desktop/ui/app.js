"use strict";

const pending = new Map();
let serial = 0;
const windowsHost = window.chrome?.webview;
const send = (data) =>
  windowsHost
    ? windowsHost.postMessage(data)
    : window.webkit.messageHandlers.studio.postMessage(JSON.stringify(data));
windowsHost?.addEventListener("message", ({ data }) => window.receiveStudioMessage(data));
function request(payload) {
  return new Promise((resolve, reject) => {
    const requestId = String(++serial);
    let timer;
    if (payload.nativeCommand === "sourceFrame") {
      timer = setTimeout(() => {
        pending.delete(requestId);
        reject(Error("The video took too long to read. Try again."));
      }, 25000);
    }
    pending.set(requestId, { resolve, reject, timer });
    send({ ...payload, requestId });
  });
}
const native = ({ cmd, ...args }) =>
  windowsHost ? windowsCommand({ cmd, args }) : request({ nativeCommand: cmd, ...args });
const engine = (args) => {
  if (args.command === "desktopLibrary" || args.command === "libraryTrash")
    return request({ ...args, root: init.outputRoot, useLibraries: true });
  return request(args.command === "listTakes" ? { ...args, root: init.outputRoot } : args);
};
const folderName = (path) => path.split(/[\\/]/).filter(Boolean).at(-1) || path;
const pathKey = (path) =>
  windowsHost && path
    ? path
        .replaceAll("\\", "/")
        .replace(/^\/(?=[A-Za-z]:\/)/, "")
        .replace(/\/+$/, "")
        .toLowerCase()
    : path;
const page = () => document.body.dataset.page;
const project = () => ({ directory: take.directory });
const prefs = JSON.parse(localStorage.getItem("preferences") || "{}");
const storePrefs = () => {
  if (!init?.smoke)
    localStorage.setItem(
      "preferences",
      JSON.stringify(prefs, (key, value) =>
        /^iphone:[a-f0-9]{32}$/.test(typeof value === "string" ? value : "") ? "iphone:paired" : value,
      ),
    );
};
const config = () => edit.scene.renderSettings;
const defaults = {
  exportFps: 30,
  exportHeight: 0,
  zoomScale: 1,
  autoZoom: false,
  camExposure: 0,
  camContrast: 0,
  camSaturation: 0,
  camWarmth: 0,
};
const baseExtras = {
  cursor: {
    visible: true,
    smoothed: true,
    emphasizesClicks: true,
    cursorScale: 1.5,
    ink: "graphite",
    effect: "ring",
  },
  smartCamera: false,
  zoomEnabled: true,
  strength: "medium",
  segments: [],
  masks: [],
  manualZoom: [],
  audioRegions: [],
  textOverlays: [],
  pauseMessage: "",
  microphoneVolume: 1,
  systemAudioVolume: 1,
};
let init,
  library = [],
  take,
  edit,
  metadata,
  playback,
  transcript,
  mistakes,
  clicks = [],
  map,
  capture,
  lastProject;
let playing = false,
  recording = false,
  paused = false,
  position = 0,
  duration = 0,
  opening = 0,
  busy = false;
let tab = "layout",
  layer = "layout",
  detailTab = "Transcript",
  focusMode = false,
  captureInspector = false;
let filter = "",
  previewTimer,
  previousPage,
  recordedSeconds = 0;
const enabledPreview = () => prefs.preview !== false;
const historyBack = [],
  historyForward = [];
let saved = Promise.resolve();
const thumbnails = new Map();

function applyDesktopKeys(keys) {
  init.desktopKeys = keys;
  init.canStopGlobally = !!keys.stop;
  if (prefs.portalShortcuts) {
    prefs.desktopKeys = keys;
    storePrefs();
  }
}
window.receiveStudioMessage = (data) => {
  if (data.event === "portalShortcuts") return applyDesktopKeys(data.shortcuts);
  if (data.event === "voiceProgress") return voiceProgress(data);
  if (data.event === "recordingTime") {
    recordedSeconds = data.seconds;
    updateLiveCall(recordedSeconds);
    phoneCamera.peak = data.micPeak || 0;
    updateMicrophone(data.micPeak);
    if (recording) {
      recordingClock();
      refreshFocusedWindow();
    }
    return;
  }
  if (data.event === "monitorFailed") return monitorFailed();
  if (data.event === "pauseShortcut") {
    if (!paused) $("pause")?.click();
    return;
  }
  if (data.event === "toggleControls") {
    toggleHiddenControls().catch(failure);
    return;
  }
  if (data.event === "stopShortcut" || data.event === "captureStopped") {
    $("stop")?.click();
    return;
  }
  if (data.requestId) {
    const handler = pending.get(data.requestId);
    pending.delete(data.requestId);
    if (handler) {
      if (handler.timer) clearTimeout(handler.timer);
      data.ok ? handler.resolve(data.payload) : handler.reject(Error(data.error));
    }
  } else if (data.event === "frame") {
    if (data.mode === "recording") return showMonitorFrame(data);
    if (data.mode === "preview" && recordingAreaReady(data.dataUrl)) return;
    if ((page() === "capture") !== (data.mode === "preview") || recording) return;
    if (page() === "capture" && (!enabledPreview() || (!capture?.screen && !capture?.camera))) return;
    $("frame").onload = page() === "editor" && tab === "text" ? refreshTitleStyles : null;
    $("frame").src = data.dataUrl;
    $("frame").hidden = false;
    $("placeholder").replaceChildren();
    if (data.mode === "preview") {
      updateTitles();
      if ($("placement").hidden) updatePlacement();
    }
    if (data.mode === "playback") {
      position = Math.min(duration, data.timeSec);
      updatePosition();
    }
  } else if (data.event === "playbackState") {
    playing = data.playing;
    if (data.ended) {
      position = 0;
      if (audition) endAudition().then(refreshCleanup).catch(failure);
    }
    updatePosition();
  } else if (data.event === "progress" && $("progress")) {
    $("progress").value = data.value;
    $("percent").textContent = Math.floor(data.value * 100) + "%";
  } else if (data.event === "notice") {
    notify(data.text);
  } else if (data.event === "mediaError") {
    if (pickingArea && $("areaHelp")) {
      $("areaHelp").textContent = data.error;
      return;
    }
    placeholder({ glyph: "screen", title: "Preview unavailable", detail: data.error });
  }
};

function placeholder({ glyph, title, detail = "", action = "" }) {
  $("frame").hidden = $("placement").hidden = true;
  $("titles").replaceChildren();
  $("placeholder").innerHTML = `${icon(glyph)}<h2>${esc(title)}</h2><p>${esc(detail)}</p>${action}`;
}
function fitStage() {
  const view = $("viewport");
  if (!edit || !view.clientWidth) return;
  const ratio = edit.scene.canvasWidth / edit.scene.canvasHeight;
  const inset = page() === "capture" ? Math.min(58, view.clientHeight * 0.08) : 0;
  const width = Math.min(view.clientWidth - inset, (view.clientHeight - inset) * ratio);
  $("stage").style.width = width + "px";
  $("stage").style.height = width / ratio + "px";
  updatePlacement();
}
new ResizeObserver(fitStage).observe($("viewport"));
function previewSwitch() {
  return toggle({ id: "live", label: "Live preview", on: enabledPreview() });
}
function bindPreview() {
  click({
    id: "live",
    run: () => {
      prefs.preview = !enabledPreview();
      storePrefs();
      if (page() === "capture") {
        inputs();
        preview();
      } else nav();
    },
  });
}
function nav() {
  const hidden = focusMode || !!prefs.sidebarHidden;
  $("nav").hidden = hidden;
  $("sidebar").setAttribute("aria-expanded", String(!hidden));
  $("sidebar").disabled = focusMode;
  for (const [id, destination] of Object.entries({
    new: "capture",
    recordings: "library",
    shared: "shared",
    resume: "editor",
    settings: "settings",
  })) {
    const button = $(id);
    button.classList.toggle("active", page() === destination);
    button.setAttribute("aria-current", page() === destination ? "page" : "false");
  }
  $("resume").disabled = !lastProject && !(page() === "library" && take && playback);
  $("resume").title =
    recordingLabel(lastProject?.title) ||
    (page() === "library" && recordingLabel(take?.title)) ||
    "Choose a recording in Library";
  $("paneDivider").hidden = $("inspector").hidden;
  updatePaneWidth();
}
function setPage(next) {
  stopSpeakerSample();
  resetSelection();
  document.body.dataset.page = next;
  $("locationNotice").hidden = true;
  selectPlacement(null);
  focusMode = false;
  for (const id of ["left", "heading", "dock", "detail", "inspector", "tools", "timeline", "toolbar"])
    $(id).replaceChildren();
  $("workspace").hidden = next === "shared" || next === "settings";
  $("preferences").hidden = next !== "settings";
  $("preferences").replaceChildren();
  $("sharedLibrary").hidden = next !== "shared";
  $("sharedLibrary").replaceChildren();
  $("left").hidden = next === "editor";
  $("timeline").hidden = next !== "editor";
  $("inspector").hidden = next !== "editor";
  $("tools").hidden = next !== "editor";
  $("guides").hidden = true;
  $("placement").hidden = $("caption").hidden = true;
  $("viewport").classList.remove("empty");
  $("titles").replaceChildren();
  $("unpicked").hidden = true;
  $("unpicked").replaceChildren();
  nav();
}
async function leave() {
  clearTimeout(phoneCamera.pageTimer);
  clearTimeout(colorPreviewTimer);
  layoutPane = "layout";
  textPane = "text";
  currentTitle = null;
  newTitle = "";
  newPreset = "title";
  compareOriginal = false;
  gradeRole = "camera";
  colorPane = "looks";
  cancelTextDrag?.();
  textCanvas.hidden = true;
  speechObserver?.disconnect();
  speechStrip = null;
  stopPrivacyScan();
  resetPrivacy();
  clearLookPreview(false);
  voiceJob = null;
  voiceBefore = false;
  selectedZoomPoint = -1;
  resetCleanup();
  ++opening;
  clearTimeout(previewTimer);
  await saved.catch(() => {});
  await native({ cmd: "closePlayback" });
  playback = null;
  playing = false;
  $("frame").hidden = true;
  $("frame").removeAttribute("src");
}
const describe = (item) =>
  [
    item.screenPath && "Screen",
    item.cameraPath && "Camera",
    item.microphonePath && "Mic",
    item.systemAudioPath && "System audio",
  ]
    .filter(Boolean)
    .join(" · ");
function highlight() {
  all(".clip").forEach((button) => {
    const active = selectedClips.size
      ? selectedClips.has(button.dataset.path)
      : button.dataset.path === take?.directory;
    button.classList.toggle("active", active);
    button.setAttribute("aria-pressed", String(active));
  });
}
async function selectRecording(item) {
  resetSelection();
  selectionAnchor = libraryFocus = item?.directory || "";
  if (!item) {
    const ticket = opening + 1;
    await leave();
    if (page() !== "library" || ticket !== opening) return;
    const narrow = filter || collection !== "All";
    take = edit = null;
    $("heading").replaceChildren();
    $("detail").replaceChildren();
    $("dock").replaceChildren();
    playback = null;
    nav();
    $("viewport").classList.add("empty");
    placeholder({
      glyph: narrow ? "zoom" : "record",
      title: narrow ? "No recordings found" : "No recordings yet",
      detail: narrow ? "Try a different search or filter." : "Your first recording will show up here.",
      action: narrow ? "" : '<button id="first" class="record big"><i></i>New Recording</button>',
    });
    if ($("first")) click({ id: "first", run: newRecording });
    return;
  }
  $("viewport").classList.remove("empty");
  $("titles").replaceChildren();
  await load(item);
}
async function load(item) {
  stopPrivacyScan();
  resetPrivacy();
  const token = ++opening;
  await saved.catch(() => {});
  if (token !== opening) return;
  playing = false;
  take = item;
  edit = playback = null;
  voiceJob = null;
  voiceBefore = false;
  selectedCaption = null;
  visibleCaptions = [];
  ++captionLoad;
  position = duration = 0;
  historyBack.length = historyForward.length = 0;
  clearRange();
  originalTime = false;
  railTime = null;
  highlight();
  $("heading").replaceChildren();
  $("detail").replaceChildren();
  $("dock").replaceChildren();
  $("caption").hidden = $("placement").hidden = true;
  placeholder({ glyph: "library", title: "Opening recording…" });
  try {
    await native({ cmd: "closePlayback" });
    const directory = item.directory;
    const [opened, info, zoom] = await Promise.all([
      engine({ command: "openTake", directory }),
      native({ cmd: "metadata", directory }),
      engine({ command: "loadCursorZoom", directory, targetScale: 1.65 }),
    ]);
    if (token !== opening) return;
    take = opened.take;
    if (init.agentRender && windowsHost) take.directory = directory;
    metadata = info;
    transcript = opened.transcript;
    mistakes = opened.mistakes;
    clicks = zoom.events;
    edit = {
      scene: { ...take.scene, ...info.scene },
      cuts: info.cuts ?? take.cuts,
      captions: info.captions ?? opened.captions,
      extras: { ...copy(baseExtras), ...info.extras },
    };
    for (const item of [...edit.extras.masks, ...edit.extras.textOverlays, ...edit.captions.cues])
      item.id ||= crypto.randomUUID();
    edit.extras.cursor = { ...baseExtras.cursor, ...info.extras?.cursor };
    const original = info.original || {};
    if (original.canvasBackgroundStyle && !edit.extras.backdrop)
      edit.extras.backdrop = original.canvasBackgroundStyle;
    for (const key of [
      "canvasPadding",
      "cameraShadowEnabled",
      "screenShadowEnabled",
      "cameraContentMode",
      "screenContentMode",
    ]) {
      if (key in original) edit.scene[key] = original[key];
    }
    for (const source of ["screen", "camera"]) {
      const key = source + "CornerRadius";
      if (key in original)
        edit.scene[key] = Math.round(
          original[key] *
            Math.min(
              edit.scene.canvasWidth * edit.scene[source + "Frame"].width,
              edit.scene.canvasHeight * edit.scene[source + "Frame"].height,
            ),
        );
    }
    edit.scene.renderSettings = { ...defaults, ...edit.scene.renderSettings, ...info.renderSettings };
    for (const layer of [edit.scene, ...edit.extras.segments.map((item) => item.layout)]) {
      if (!take.cameraPath) layer.cameraEnabled = false;
      if (!take.screenPath) layer.screenEnabled = false;
    }
    fitStage();
    const media = await native({ cmd: "openTakePlayback", ...payload() });
    if (token === opening && info.missingBackgrounds?.length)
      notify(
        "A background image is missing. Restore the Backgrounds folder or choose another image in Layout.",
      );
    if (token !== opening) return;
    playback = media;
    if (page() === "editor" && edit.extras.microphoneVolume) synchronizeVoice();
    duration = media.durationSec;
    await refreshCaptions();
    if (token !== opening) return;
    const timing = await engine({ command: "computeTimeMap", duration, cuts: edit.cuts });
    if (token !== opening) return;
    map = timing;
    if (page() === "library") {
      nav();
      libraryDetail();
    } else {
      lastProject = take;
      nav();
      editor();
    }
    fitStage();
    updatePosition();
  } catch (error) {
    if (token !== opening) return;
    playback = null;
    if (init?.agentRender) throw error;
    nav();
    placeholder({
      glyph: "screen",
      title: "Cannot open recording",
      detail: error.message,
      action: '<button id="backToLibrary">Back to Recordings</button>',
    });
    click({ id: "backToLibrary", run: showLibrary });
  }
}
function sourceInfo() {
  const source = playback.inputs.screen || playback.inputs.camera;
  return `${source.width} × ${source.height} · Source FPS ${Number(source.fps.toFixed(2))}`;
}
async function openEditor(item) {
  if (!item || busy || recording) return;
  await leave();
  setPage("editor");
  tab = "layout";
  await load(item);
}
const reveal = () => native({ cmd: "revealInExplorer", path: take.directory });
const folder = () => native({ cmd: "revealInExplorer", path: init.outputRoot });
async function checkInterruptedRecordings() {
  const wait = setTimeout(() => {
    modal(`<div class="stack" id="recoveryWait"><h2>Recovering recordings</h2>
      <p>Saving playable copies in Library. Your original files stay in place.</p>
      <progress aria-label="Checking recordings"></progress></div>`);
  }, 900);
  busy = true;
  try {
    const { items } = await native({ cmd: "recoverRecordings" });
    return items;
  } catch (error) {
    if (init.smoke) throw error;
    return [{ directory: init.outputRoot, error: error.message }];
  } finally {
    clearTimeout(wait);
    if ($("recoveryWait")) $("sheet").close();
    busy = false;
  }
}
async function showRecovery(items) {
  activeFolder = filter = "";
  collection = "All";
  await showLibrary();
  const success = items.filter((item) => !item.error);
  const title =
    success.length === 0
      ? "Recording interrupted"
      : success.length === 1
        ? "Recording recovered"
        : "Recordings recovered";
  modal(`<div class="stack"><h2>${title}</h2>
    <p>${success.length ? "Library contains the playable copies. The last few seconds may be missing." : "Check the folder and available disk space, then reopen BlitzRecorder to retry."} The original files are untouched.</p>
    <div class="trashList">${items
      .map(
        (item) => `<div class="line">
      <div class="column grow"><strong class="ellipsis" title="${esc(item.directory)}">${esc(folderName(item.directory))}</strong>
      ${(item.error ? [item.error] : item.notes).map((note) => `<small>${esc(note)}</small>`).join("")}</div>
      <button data-recovery>${item.error ? "Show folder" : "Open in editor"}</button></div>`,
      )
      .join("")}</div>
    <div class="actions"><button data-close>Done</button></div></div>`);
  for (const [index, button] of all("[data-recovery]").entries()) {
    const item = items[index];
    button.onclick = async () => {
      try {
        if (item.error) return await native({ cmd: "revealInExplorer", path: item.directory });
        const found = library.find((project) => pathKey(project.directory) === pathKey(item.directory));
        if (!found) throw Error("The recovered project could not be found in Library.");
        $("sheet").close();
        await openEditor(found);
      } catch (error) {
        failure(error);
      }
    };
  }
}
async function boot() {
  all("[data-icon]").forEach((button) => button.insertAdjacentHTML("afterbegin", icon(button.dataset.icon)));
  init = await native({ cmd: "getInit" });
  if (init.shortcutPortal && prefs.portalShortcuts) applyDesktopKeys(prefs.desktopKeys || {});
  init.backgrounds = await engine({ command: "desktopBackgrounds" });
  recentImages = (await engine({ command: "recentDesktopImages" })).items;
  applyAppearance();
  bindPaneResize();
  sidebarActions();
  click({
    id: "sidebar",
    run: () => {
      prefs.sidebarHidden = !prefs.sidebarHidden;
      storePrefs();
      nav();
      fitStage();
    },
  });
  click({ id: "new", run: newRecording });
  click({ id: "recordings", run: () => browseFolder("") });
  click({ id: "shared", run: showShared });
  click({ id: "resume", run: () => page() !== "editor" && openEditor(lastProject || take) });
  click({ id: "settings", run: settings });
  if (init.agentRender) return renderForAgent();
  const recovered = await checkInterruptedRecordings();
  if (recovered.length) await showRecovery(recovered);
  if (init.smoke) {
    if (!recovered.length) await showLibrary();
    await smoke(recovered);
  } else if (!recovered.length) await newRecording();
}
window.addEventListener("DOMContentLoaded", () =>
  boot().catch((error) => {
    if (init?.agentRender) {
      send({ nativeCommand: "agentRenderFinished", result: "Export failed. " + error.message });
      return;
    }
    failure(error);
    if (init?.smoke || windowsHost)
      send({ nativeCommand: "studioReady", result: String(error) + " " + error.stack });
  }),
);
