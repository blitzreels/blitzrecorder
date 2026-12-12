"use strict";

const layouts = [
  { id: "Shorts 9:16", label: '<span class="compact">Vertical · </span>9:16', icon: "vertical" },
  { id: "YouTube 16:9", label: '<span class="compact">Landscape · </span>16:9', icon: "landscape" },
  { id: "Square 1:1", label: '<span class="compact">Square · </span>1:1', icon: "square" },
];
const scenes = [
  { id: "screen", label: "Screen only", preset: "Screen Fullscreen" },
  { id: "pip", label: "Picture in picture", preset: "Camera Inset" },
  { id: "side", label: "Side by side", preset: "Webcam Left" },
  { id: "right", label: "Camera right", preset: "Camera Right" },
  { id: "split", label: "Split", preset: "Equal Split" },
  { id: "stack", label: "Split", preset: "Screen 50%" },
  { id: "camera", label: "Camera only", preset: "Webcam Fullscreen" },
];
const layoutName = () =>
  layouts[
    edit.scene.canvasHeight > edit.scene.canvasWidth
      ? 0
      : edit.scene.canvasWidth === edit.scene.canvasHeight
        ? 2
        : 1
  ].id;
const layoutKeys = [
  "screenFrame",
  "cameraFrame",
  "cameraShape",
  "screenEnabled",
  "cameraEnabled",
  "layerOrder",
];
const extractLayout = (scene) => Object.fromEntries(layoutKeys.map((key) => [key, copy(scene[key])]));
function currentScene() {
  const part = edit.extras.segments.filter((section) => section.time <= position).at(-1);
  return part ? { ...edit.scene, ...part.layout } : edit.scene;
}
function sceneId() {
  const s = currentScene();
  if (!s.cameraEnabled) return "screen";
  if (!s.screenEnabled) return "camera";
  if (s.screenFrame.height < 0.8) return "stack";
  if (s.screenFrame.width > 0.9) return "pip";
  return s.cameraFrame.x < s.screenFrame.x ? "side" : s.screenFrame.width < 0.55 ? "split" : "right";
}
function has(key) {
  return page() === "capture" ? !!capture[key] : !!take?.[key + "Path"];
}
function sceneChoices(dock) {
  return scenes
    .filter((item) => {
      if (item.id === "screen") return has("screen");
      if (item.id === "camera") return has("camera");
      if (!has("screen") || !has("camera")) return false;
      if (item.id === "pip") return true;
      if (layoutName() === layouts[0].id) return item.id === "stack";
      return item.id !== "stack" && (!dock || item.id === "side");
    })
    .map(
      (item) => `<button class="choice ${item.id === sceneId() ? "active" : ""}" data-scene="${item.id}"
    aria-label="${item.label}" title="${item.label}"><span class="picture ${item.id}"><i></i><b></b></span>
    <span class="${dock ? "compact" : ""}">${item.label}</span></button>`,
    )
    .join("");
}
async function preset({ id, layout = layoutName() }) {
  if (layout === layouts[0].id && ["right", "side", "split"].includes(id)) id = "stack";
  if (layout !== layouts[0].id && id === "stack") id = "side";
  const item = scenes.find((scene) => scene.id === id);
  return engine({ command: "applyPreset", preset: item.preset, layout });
}
async function chooseScene({ id, layout = layoutName() }) {
  const next = await preset({ id, layout });
  change(() => {
    if (layout !== layoutName()) {
      edit.scene.canvasWidth = next.canvasWidth;
      edit.scene.canvasHeight = next.canvasHeight;
    }
    const target =
      edit.extras.segments.filter((section) => section.time <= position).at(-1)?.layout || edit.scene;
    Object.assign(target, extractLayout(next));
  });
  if (page() === "capture") captureChrome();
  else editor();
}
function bindChoices() {
  all("[data-scene]").forEach((button) => (button.onclick = () => chooseScene({ id: button.dataset.scene })));
  all("[data-format]").forEach(
    (button) => (button.onclick = () => chooseScene({ id: sceneId(), layout: button.dataset.format })),
  );
}
function formatOptions() {
  return segment({ key: "format", values: layouts, value: layoutName() });
}
function capturePayload() {
  return {
    ...capture,
    scene: edit.scene,
    extras: edit.extras,
    display: init.devices.screen.find((device) => device.id === capture.screen),
  };
}
async function newRecording() {
  if (busy || recording || page() === "capture") return;
  busy = true;
  previousPage = page();
  try {
    await leave();
    init.devices = await native({ cmd: "devices" });
    capture = { fps: prefs.fps || 30 };
    for (const [key, items] of Object.entries(init.devices)) {
      const selected = prefs.devices?.[key];
      const available = items.find((item) => item.id === selected);
      capture[key] =
        items[0]?.id === "portal"
          ? ""
          : (available?.id ?? (selected === undefined && key !== "camera" ? items[0]?.id || "" : ""));
    }
    const scene = copy(prefs.scene || (await preset({ id: "screen", layout: layouts[1].id })));
    edit = { scene, extras: copy(baseExtras), cuts: [] };
    if (prefs.backdrop) edit.extras.backdrop = prefs.backdrop;
    edit.scene.renderSettings = { ...defaults, ...scene.renderSettings, exportFps: capture.fps };
    position = 0;
    layer = "layout";
    setPage("capture");
    await syncScene();
    captureChrome();
    preview();
  } finally {
    busy = false;
  }
}
async function syncScene() {
  const id = capture.screen
    ? capture.camera
      ? ["camera", "screen"].includes(sceneId())
        ? "pip"
        : sceneId()
      : "screen"
    : "camera";
  if (id !== sceneId()) Object.assign(edit.scene, extractLayout(await preset({ id })));
}
function inputs() {
  const labels = { screen: "Screen", camera: "Camera", mic: "Microphone", systemAudio: "System audio" };
  $("left").innerHTML =
    Object.entries(labels)
      .map(([id, label]) => {
        const values = [
          { id: "", label: id === "mic" || id === "systemAudio" ? "Mute" : "No " + label.toLowerCase() },
          ...init.devices[id],
        ];
        return `<div class="field"><label for="${id}">${label} ${capture[id] ? '<i class="dot"></i>' : ""}</label>
      ${picker({ id, label, values, value: capture[id] })}</div>`;
      })
      .join("") +
    `<button id="rescan" class="quiet">${icon("refresh")}Refresh devices</button>
    <div class="grow"></div>${previewSwitch()}`;
  for (const key of Object.keys(labels))
    $(key).onchange = async (e) => {
      capture[key] = e.target.value;
      prefs.devices = Object.fromEntries(Object.keys(labels).map((name) => [name, capture[name]]));
      await syncScene();
      layer = "layout";
      captureChrome();
      preview();
    };
  click({
    id: "rescan",
    run: async () => {
      init.devices = await native({ cmd: "devices" });
      for (const key of Object.keys(labels)) {
        if (!init.devices[key].some((item) => item.id === capture[key])) capture[key] = "";
      }
      await syncScene();
      captureChrome();
      preview();
    },
  });
  bindPreview();
}
function captureChrome() {
  $("toolbar").innerHTML = `<div class="row">${tool({ id: "back", glyph: "back", label: "Back" })}
    <button class="quiet" id="destination">${icon("folder")}<span class="compact">${esc(activeFolder || folderName(init.outputRoot))}</span></button></div>
    <div class="row">${formatOptions()}${picker({
      id: "fps",
      label: "Recording frame rate",
      value: capture.fps,
      values: [24, 30, 60].map((id) => ({ id, label: id + " fps" })),
    })}</div>
    <div class="row">${tool({ id: "captureSettings", glyph: "settings", label: "Recording settings" })}
    ${tool({ id: "showGuides", glyph: "guides", label: "Framing guides", active: guides })}
    ${tool({ id: "layers", glyph: "panel", label: "Show or hide inspector", active: captureInspector })}</div>`;
  inputs();
  $("dock").innerHTML = `<div class="capsule row"><div id="scenes">${sceneChoices(true)}</div>
    <button id="record" class="record"><i></i>Record</button></div>`;
  $("record").disabled = !capture.screen && !capture.camera;
  $("record").title = !init.canStopGlobally ? "Record" : "Record · Ctrl Shift R to stop from any window";
  $("fps").onchange = () => {
    prefs.fps = capture.fps = config().exportFps = Number($("fps").value);
    storePrefs();
  };
  click({ id: "destination", run: folder });
  click({ id: "captureSettings", run: settings });
  click({ id: "back", run: () => (previousPage === "editor" ? openEditor(lastProject) : showLibrary()) });
  click({
    id: "showGuides",
    run: () => {
      guides = !guides;
      $("guides").hidden = !guides;
      $("showGuides").classList.toggle("on", guides);
    },
  });
  click({
    id: "layers",
    run: () => {
      captureInspector = !captureInspector;
      captureChrome();
    },
  });
  click({ id: "record", run: record });
  $("inspector").hidden = !captureInspector;
  if (captureInspector) inspector();
  bindChoices();
  fitStage();
}
function preview() {
  clearTimeout(previewTimer);
  prefs.scene = copy(edit.scene);
  prefs.backdrop = edit.extras.backdrop;
  storePrefs();
  fitStage();
  if (!capture.screen && !capture.camera) {
    native({ cmd: "stopPreview" });
    placeholder({
      glyph: "screen",
      title: "Choose a screen or camera",
      detail: init.devices.screen.length
        ? "Select a source in Inputs to start recording."
        : "No screen available. Check your desktop session or choose a camera.",
    });
    return;
  }
  if (!enabledPreview()) {
    native({ cmd: "stopPreview" });
    placeholder({
      glyph: "privacy",
      title: "Live preview is off",
      detail: "Your selected sources start when you record.",
      action: '<button id="enable">Turn on preview</button>',
    });
    click({ id: "enable", run: () => $("live").click() });
    return;
  }
  if ($("frame").hidden) placeholder({ glyph: "screen", title: "Starting preview…" });
  previewTimer = setTimeout(async () => {
    try {
      await native({ cmd: "startPreview", ...capturePayload() });
    } catch (error) {
      placeholder({ glyph: "screen", title: "Preview unavailable", detail: error.message });
    }
  }, 110);
}
function lockCapture(locked) {
  for (const id of ["left", "inspector", "toolbar", "pip"]) $(id).inert = locked;
}
let cancelCountdown = false;
async function record() {
  if (busy || recording) return;
  busy = true;
  lockCapture(true);
  cancelCountdown = false;
  clearTimeout(previewTimer);
  try {
    for (let second = prefs.delay ?? 3; second > 0; second--) {
      $("dock").innerHTML =
        `<div class="row"><h2>Recording in ${second}</h2><button id="cancel">Cancel</button></div>`;
      $("cancel").onclick = () => {
        cancelCountdown = true;
      };
      await new Promise((resolve) => setTimeout(resolve, 1000));
      if (cancelCountdown) {
        captureChrome();
        preview();
        return;
      }
    }
    $("dock").textContent = "Starting recording…";
    recordedSeconds = 0;
    await native({ cmd: "startRecording", ...capturePayload(), minimize: prefs.minimize !== false });
    recording = true;
    paused = false;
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
    $("pip").hidden = true;
    $("dock").innerHTML =
      `<div class="capsule row"><div id="scenes">${sceneChoices(true)}</div><button id="pause">${icon("pause")}Pause</button>
      <strong id="elapsed">${timecode(recordedSeconds)}</strong><button class="record stop" id="stop"><i></i>Stop</button></div>`;
    all("[data-scene]").forEach(
      (button) =>
        (button.onclick = async () => {
          const next = await preset({ id: button.dataset.scene });
          await native({ cmd: "switchScene", layout: extractLayout(next) });
          all("[data-scene]").forEach((item) => item.classList.toggle("active", button === item));
        }),
    );
    click({
      id: "pause",
      run: async () => {
        const control = $("pause");
        control.disabled = true;
        const reply = await native({ cmd: "pauseRecording" }).finally(() => (control.disabled = false));
        if (!$("pause")) return;
        paused = reply.paused;
        $("pause").innerHTML = paused ? icon("play") + "Resume" : icon("pause") + "Pause";
        placeholder({
          glyph: paused ? "pause" : "record",
          title: paused ? "Paused" : "Recording",
          detail: paused ? "Capture has stopped. Resume to continue this recording." : "",
        });
      },
    });
    $("pause").title = "Pause all recording inputs";
    click({ id: "stop", run: stopRecording });
  } catch (error) {
    captureChrome();
    preview();
    throw error;
  } finally {
    busy = false;
    lockCapture(recording);
  }
}
async function stopRecording() {
  if (!recording || busy) return;
  busy = true;
  $("dock").textContent = "Saving recording…";
  try {
    const { takeDir } = await native({ cmd: "stopRecording" });
    recording = busy = false;
    lockCapture(false);
    filter = "";
    await assignFolder(takeDir).catch(failure);
    library = await engine({ command: "listTakes" });
    await openEditor({ directory: takeDir });
  } catch (error) {
    recording = busy = false;
    lockCapture(false);
    captureChrome();
    preview();
    throw error;
  }
}
