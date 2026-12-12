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
    pending.set(requestId, { resolve, reject });
    send({ ...payload, requestId });
  });
}
const native = ({ cmd, ...args }) =>
  windowsHost ? windowsCommand({ cmd, args }) : request({ nativeCommand: cmd, ...args });
const engine = (args) => request(args.command === "listTakes" ? { ...args, root: init.outputRoot } : args);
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
  if (!init?.smoke) localStorage.setItem("preferences", JSON.stringify(prefs));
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
  cursor: { smoothed: true, emphasizesClicks: true, cursorScale: 1.5, ink: "graphite", effect: "ring" },
  smartCamera: false,
  zoomEnabled: true,
  strength: "medium",
  segments: [],
  masks: [],
  manualZoom: [],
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
  guides = false,
  previewTimer,
  previousPage,
  recordedSeconds = 0;
const enabledPreview = () => prefs.preview !== false;
const historyBack = [],
  historyForward = [];
let saved = Promise.resolve();
const thumbnails = new Map();

window.receiveStudioMessage = (data) => {
  if (data.event === "recordingTime") {
    recordedSeconds = data.seconds;
    if ($("elapsed")) $("elapsed").textContent = timecode(recordedSeconds);
    return;
  }
  if (data.event === "stopShortcut" || data.event === "captureStopped") {
    $("stop")?.click();
    return;
  }
  if (data.requestId) {
    const handler = pending.get(data.requestId);
    pending.delete(data.requestId);
    if (handler) data.ok ? handler.resolve(data.payload) : handler.reject(Error(data.error));
  } else if (data.event === "frame") {
    if ((page() === "capture") !== (data.mode === "preview") || recording) return;
    if (page() === "capture" && !enabledPreview()) return;
    $("frame").src = data.dataUrl;
    $("frame").hidden = false;
    $("placeholder").replaceChildren();
    if (data.mode === "playback") {
      position = Math.min(duration, data.timeSec);
      updatePosition();
    }
  } else if (data.event === "playbackState") {
    playing = data.playing;
    if (data.ended) position = 0;
    updatePosition();
  } else if (data.event === "progress" && $("progress")) {
    $("progress").value = data.value;
    $("percent").textContent = Math.floor(data.value * 100) + "%";
  } else if (data.event === "notice") {
    notify(data.text);
  } else if (data.event === "mediaError") {
    placeholder({ glyph: "screen", title: "Preview unavailable", detail: data.error });
  }
};

function placeholder({ glyph, title, detail = "", action = "" }) {
  $("frame").hidden = true;
  $("placeholder").innerHTML = `${icon(glyph)}<h2>${esc(title)}</h2><p>${esc(detail)}</p>${action}`;
}
function fitStage() {
  const view = $("viewport");
  if (!edit || !view.clientWidth) return;
  const ratio = edit.scene.canvasWidth / edit.scene.canvasHeight;
  const width = Math.min(view.clientWidth, view.clientHeight * ratio);
  $("stage").style.width = width + "px";
  $("stage").style.height = width / ratio + "px";
  positionCamera();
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
  $("nav").hidden = page() === "capture" || focusMode;
  $("recordings").classList.toggle("active", page() === "library");
  $("shared").classList.toggle("active", page() === "shared");
  $("count").textContent = library.length;
  $("resume").hidden = !lastProject;
  $("resume").classList.toggle("active", page() === "editor");
  $("projectName").textContent = lastProject?.title || "";
  renderFolders();
  $("navPreview").innerHTML = page() === "capture" ? "" : previewSwitch();
  if (page() !== "capture") bindPreview();
}
function setPage(next) {
  document.body.dataset.page = next;
  focusMode = false;
  for (const id of ["left", "heading", "dock", "detail", "inspector", "tools", "timeline", "toolbar"])
    $(id).replaceChildren();
  $("workspace").hidden = next === "shared";
  $("sharedLibrary").hidden = next !== "shared";
  $("sharedLibrary").replaceChildren();
  $("left").hidden = next === "editor";
  $("timeline").hidden = next !== "editor";
  $("inspector").hidden = next !== "editor";
  $("tools").hidden = next !== "editor";
  $("guides").hidden = next !== "capture" || !guides;
  $("pip").hidden = $("caption").hidden = true;
  $("viewport").classList.remove("empty");
  nav();
}
async function leave() {
  ++opening;
  clearTimeout(previewTimer);
  await saved.catch(() => {});
  await native({ cmd: "closePlayback" });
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
const filtered = () =>
  library.filter((item) => inFolder(item) && item.title.toLowerCase().includes(filter.toLowerCase()));
async function showLibrary() {
  if (recording || busy) return;
  const selected = take?.directory || lastProject?.directory;
  await leave();
  library = await engine({ command: "listTakes" });
  setPage("library");
  $("toolbar").innerHTML =
    `<h2 class="grow ellipsis">${esc(activeFolder ? components(activeFolder).join(" › ") : "Recordings")}</h2>
  ${activeFolder && !library.some(inFolder) && !folderIndex.paths.some((path) => path !== activeFolder && inside({ name: path, parent: activeFolder })) ? '<button id="unpinFolder">Remove empty folder</button>' : ""}
  ${segment({
    key: "view",
    value: prefs.view || "list",
    values: [
      { id: "list", icon: "list", label: "List" },
      { id: "grid", icon: "grid", label: "Grid" },
    ],
  })}
    <button id="import">${icon("import")}Import video…</button>${tool({ id: "refresh", glyph: "refresh", label: "Refresh recordings" })}`;
  $("left").innerHTML =
    `<input type="search" id="search" placeholder="Search recordings" aria-label="Search recordings"
    value="${esc(filter)}"><div class="column" id="clips"></div>`;
  $("search").oninput = (event) => {
    filter = event.target.value;
    listClips();
    if (!filtered().some((item) => item.directory === take?.directory)) selectRecording(filtered()[0]);
  };
  all("[data-view]").forEach(
    (button) =>
      (button.onclick = () => {
        prefs.view = button.dataset.view;
        storePrefs();
        listClips();
      }),
  );
  if ($("unpinFolder")) click({ id: "unpinFolder", run: unpinFolder });
  click({ id: "refresh", run: showLibrary });
  click({
    id: "import",
    run: async () => {
      busy = true;
      placeholder({ glyph: "import", title: "Importing video…" });
      try {
        const result = await native({ cmd: "importVideo" });
        filter = "";
        if (result.takeDir) {
          $("heading").replaceChildren();
          duration = 0;
          take = { directory: result.takeDir };
          await assignFolder(result.takeDir);
        }
      } finally {
        busy = false;
        await showLibrary();
      }
    },
  });
  listClips();
  await selectRecording(
    filtered().find((item) => pathKey(item.directory) === pathKey(selected)) || filtered()[0],
  );
}
function listClips() {
  const list = $("clips");
  all("[data-view]").forEach((button) =>
    button.classList.toggle("active", button.dataset.view === (prefs.view || "list")),
  );
  list.classList.toggle("grid", prefs.view === "grid");
  list.replaceChildren();
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries)
        if (entry.isIntersecting) {
          const img = entry.target;
          observer.unobserve(img);
          const directory = img.dataset.path;
          if (!thumbnails.has(directory))
            thumbnails.set(
              directory,
              native({ cmd: "thumbnail", directory }).catch(() => null),
            );
          thumbnails.get(directory).then((result) => {
            if (result) img.src = result.image;
          });
        }
    },
    { root: list },
  );
  for (const item of filtered()) {
    const button = document.createElement("button");
    button.className = "clip";
    button.title = item.title;
    button.dataset.path = item.directory;
    button.innerHTML = `<img alt=""><span><strong>${esc(scopedTitle(item))}</strong><small>${esc(describe(item))}</small></span>`;
    button.onclick = () => selectRecording(item);
    button.ondblclick = () => openEditor(item);
    list.append(button);
    const img = button.querySelector("img");
    img.dataset.path = item.directory;
    observer.observe(img);
  }
  highlight();
}
function highlight() {
  all(".clip").forEach((button) =>
    button.classList.toggle("active", button.dataset.path === take?.directory),
  );
}
async function selectRecording(item) {
  if (!item) {
    await leave();
    take = edit = null;
    $("heading").replaceChildren();
    $("detail").replaceChildren();
    $("dock").replaceChildren();
    $("viewport").classList.add("empty");
    placeholder({
      glyph: filter ? "zoom" : "record",
      title: filter ? "No recordings found" : "No recordings yet",
      detail: filter ? "Try another search." : "Your first recording will show up here.",
      action: filter ? "" : '<button id="first" class="record big"><i></i>New Recording</button>',
    });
    if ($("first")) click({ id: "first", run: newRecording });
    return;
  }
  $("viewport").classList.remove("empty");
  await load(item);
}
async function load(item) {
  const token = ++opening;
  await saved.catch(() => {});
  if (token !== opening) return;
  playing = false;
  take = item;
  edit = playback = null;
  position = duration = 0;
  historyBack.length = historyForward.length = 0;
  clearRange();
  highlight();
  $("heading").replaceChildren();
  $("detail").replaceChildren();
  $("dock").replaceChildren();
  $("caption").hidden = $("pip").hidden = true;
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
    edit.extras.cursor = { ...baseExtras.cursor, ...info.extras?.cursor };
    const original = info.original || {};
    const macTones = {
      ocean: "midnight",
      midnight: "midnight",
      obsidian: "obsidian",
      black: "black",
      emeraldMesh: "emeraldMesh",
    };
    if (macTones[original.canvasBackgroundStyle])
      edit.scene.backgroundStyle = macTones[original.canvasBackgroundStyle];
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
    if (token !== opening) return;
    playback = media;
    duration = media.durationSec;
    const timing = await engine({ command: "computeTimeMap", duration, cuts: edit.cuts });
    if (token !== opening) return;
    map = timing;
    if (page() === "library") libraryDetail();
    else {
      lastProject = take;
      nav();
      editor();
    }
    fitStage();
    updatePosition();
  } catch (error) {
    if (token !== opening) return;
    playback = null;
    placeholder({
      glyph: "screen",
      title: "Cannot open recording",
      detail: error.message,
      action: '<button id="backToLibrary">Back to Recordings</button>',
    });
    click({ id: "backToLibrary", run: showLibrary });
  }
}
function libraryDetail() {
  $("heading").innerHTML = `<div class="line"><div class="grow"><h1 class="ellipsis">${esc(take.title)}</h1>
    <small>${esc(new Date(metadata.created).toLocaleString())} · ${precise(map.editedDuration)}</small></div>
    ${tool({ id: "organize", glyph: "organize", label: "Rename or move to folder" })}
    ${tool({ id: "reveal", glyph: "folder", label: "Show recording folder" })}
    <button id="edit" class="big">${icon("edit")}Edit recording</button></div>`;
  click({ id: "organize", run: arrangeRecording });
  click({ id: "reveal", run: reveal });
  click({ id: "edit", run: () => openEditor(take) });
  $("dock").innerHTML = `<button id="play" aria-label="Play or pause">${icon("play")}</button>
    <small id="clock"></small><input type="range" id="scrub" step=".01" min="0" max="${duration}" value="0" aria-label="Seek">
    <small>${precise(duration)}</small>`;
  $("scrub").onchange = (event) => seek(Number(event.target.value));
  click({ id: "play", run: togglePlay });
  $("detail").innerHTML =
    segment({
      key: "detail",
      value: detailTab,
      values: ["Transcript", "Files", "Exports", "Notes"].map((label) => ({ id: label, label })),
    }) + '<div id="info" class="column"></div>';
  all("[data-detail]").forEach(
    (button) =>
      (button.onclick = () => {
        detailTab = button.dataset.detail;
        libraryDetail();
      }),
  );
  const info = $("info");
  if (detailTab === "Transcript") showTranscript(info);
  if (detailTab === "Files") {
    info.innerHTML = `<p>${esc(describe(take))} · ${sourceInfo()}</p><div class="row"><button id="rename">Rename…</button>
      <button id="showFiles">Show folder</button></div>`;
    click({ id: "showFiles", run: reveal });
    click({ id: "rename", run: arrangeRecording });
  }
  if (detailTab === "Exports") {
    info.innerHTML =
      metadata.exports
        .map(
          (
            file,
            i,
          ) => `<div class="line"><div class="column grow"><span class="ellipsis">${esc(file.name)}</span>
      <small>${esc(exportDescription(file))} · ${esc(new Date(file.created * 1000).toLocaleString())}</small></div>
      <button id="shareVariant${i}">${icon("link")}Share</button></div>`,
        )
        .join("") || "<p>No exports yet.</p>";
    if (metadata.exports.length) {
      info.insertAdjacentHTML("beforeend", '<button id="exportsFolder">Show exports in folder</button>');
      click({ id: "exportsFolder", run: reveal });
      metadata.exports.forEach((file, i) =>
        click({ id: "shareVariant" + i, run: () => shareSheet({ file: file.name }) }),
      );
    }
  }
  if (detailTab === "Notes") {
    info.innerHTML = `<textarea id="notes" rows="4" placeholder="Add notes…" aria-label="Notes">${esc(edit.extras.notes)}</textarea>`;
    $("notes").onchange = (event) => change(() => (edit.extras.notes = event.target.value));
  }
  updatePosition();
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
function settings() {
  modal(`<div class="stack"><h2>Settings</h2><div class="column"><h3>Recordings folder</h3>
    <p>${esc(init.outputRoot)}</p><button id="openFolder">${icon("folder")}Show folder</button>
    <button id="chooseFolder">Change folder…</button></div>
    ${toggle({ id: "hide", label: "Minimize when recording starts", on: prefs.minimize !== false })}
    ${picker({ id: "delay", label: "Countdown", value: prefs.delay ?? 3, values: [0, 3, 5, 10].map((id) => ({ id, label: id ? id + " second countdown" : "No countdown" })) })}
    <p>Press Ctrl N to set up a recording. ${init.canStopGlobally ? "Ctrl Shift R stops a recording from any window." : "Use Stop to finish recording."} Use Space to play or pause and Ctrl Z to undo an edit.</p>
    <button data-close>Done</button></div>`);
  click({ id: "openFolder", run: folder });
  click({
    id: "chooseFolder",
    run: async () => {
      await saved;
      const result = await native({ cmd: "chooseFolder" });
      if (!result.folder) return;
      init.outputRoot = result.folder;
      activeFolder = "";
      filter = "";
      take = lastProject = null;
      $("sheet").close();
      if (page() === "capture") {
        previousPage = "library";
        captureChrome();
      } else await showLibrary();
    },
  });
  click({
    id: "hide",
    run: () => {
      prefs.minimize = prefs.minimize === false;
      storePrefs();
      settings();
    },
  });
  $("delay").onchange = (e) => {
    prefs.delay = Number(e.target.value);
    storePrefs();
  };
}
async function boot() {
  all("[data-icon]").forEach((button) => button.insertAdjacentHTML("afterbegin", icon(button.dataset.icon)));
  init = await native({ cmd: "getInit" });
  sidebarActions();
  click({ id: "new", run: newRecording });
  click({ id: "recordings", run: () => browseFolder("") });
  click({ id: "shared", run: showShared });
  click({ id: "resume", run: () => openEditor(lastProject) });
  click({ id: "newFolder", run: createFolder });
  click({ id: "settings", run: settings });
  await showLibrary();
  if (init.smoke) await smoke();
}
window.addEventListener("DOMContentLoaded", () =>
  boot().catch((error) => {
    failure(error);
    if (init?.smoke || windowsHost)
      send({ nativeCommand: "studioReady", result: String(error) + " " + error.stack });
  }),
);
