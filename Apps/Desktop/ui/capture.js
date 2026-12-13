"use strict";

const layouts = [
  { id: "Shorts 9:16", label: '<span class="compact">Vertical · </span>9:16', icon: "vertical" },
  { id: "YouTube 16:9", label: '<span class="compact">Landscape · </span>16:9', icon: "landscape" },
  { id: "Square 1:1", label: '<span class="compact">Square · </span>1:1', icon: "square" },
];
const scenes = [
  { id: "screen", label: "Screen only", preset: "Screen Fullscreen" },
  { id: "pip", label: "Picture in picture", preset: "Camera Inset" },
  { id: "popout", label: "Pop out", preset: "Camera Inset" },
  { id: "side", label: "Side by side", preset: "Webcam Left" },
  { id: "right", label: "Camera right", preset: "Camera Right" },
  { id: "split", label: "Split", preset: "Equal Split" },
  { id: "stack", label: "Stacked", preset: "Screen 50%" },
  { id: "pair", label: "Two cameras", preset: "Webcam Fullscreen" },
  { id: "panel", label: "Screen + two cameras", preset: "Screen Fullscreen" },
  { id: "camera", label: "Camera only", preset: "Webcam Fullscreen" },
  { id: "pause", label: "Be right back", preset: "Screen Fullscreen" },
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
  "secondCameraEnabled",
  "secondCameraFrame",
  "cameraShape",
  "screenEnabled",
  "cameraEnabled",
  "layerOrder",
];
const extractLayout = (scene) =>
  Object.fromEntries(
    layoutKeys.map((key) => [key, copy(scene[key] ?? (key === "secondCameraEnabled" ? false : null))]),
  );
const selectedSection = () => edit.extras.segments.filter((section) => section.time <= position).at(-1);
function currentScene() {
  const part = selectedSection();
  return part ? { ...edit.scene, ...part.layout } : edit.scene;
}
function sceneId() {
  if (activePause()) return "pause";
  const s = currentScene();
  if (!s.cameraEnabled) return "screen";
  if (s.secondCameraEnabled) return s.screenEnabled ? "panel" : "pair";
  if (!s.screenEnabled) return "camera";
  if (s.cameraShape === "popout") return "popout";
  if (s.screenFrame.height < 0.8) return "stack";
  if (s.screenFrame.width > 0.9) return "pip";
  return s.cameraFrame.x < s.screenFrame.x ? "side" : s.screenFrame.width < 0.55 ? "split" : "right";
}
function has(key) {
  return page() === "capture" ? !!capture[key] : !!take?.[key + "Path"];
}
const combined = (layout) => (layout === layouts[0].id ? "stack" : "side");
function sceneDock() {
  const current = sceneId();
  const duo = ["camera", "screen", "pause", "pair", "panel"].includes(current)
    ? prefs.combined?.[layoutName()] || combined(layoutName())
    : current;
  const pairs = [
    [duo, "Screen + Camera"],
    ["screen", "Screen"],
    ["camera", "Camera"],
    ["pause", "Be right back"],
    ...(cameraChoices().length > 1
      ? [["pair", "Two cameras"], ...(has("screen") ? [["panel", "All sources"]] : [])]
      : []),
  ];
  const aspect = edit.scene.canvasWidth / edit.scene.canvasHeight;
  return pairs
    .map(([id, label]) => {
      const required =
        id === "pause"
          ? []
          : id === duo || id === "panel"
            ? ["screen", "camera"]
            : id === "pair"
              ? ["camera"]
              : [id];
      const missing = required.filter((key) => !has(key));
      const warning = missing.length ? "Choose " + missing.join(" and ") : "";
      const unavailable = !!missing.length && (recording || !init.devices[missing[0]].length);
      const selected = id === current;
      return `<button class="choice ${selected ? "active" : ""}" data-scene="${id}" aria-pressed="${selected}" aria-label="${label}" title="${warning || label}" ${unavailable ? "disabled" : ""}>
      <span class="miniScene"><span class="picture ${id}" style="--scene-ratio:${aspect}"><i></i><b></b></span>
      ${warning ? `<span class="unavailable">${icon("warning")}</span>` : ""}</span>
      <span class="sceneLabel">${label}</span></button>`;
    })
    .join("");
}
function sceneChoices(dock) {
  if (dock) return sceneDock();
  return scenes
    .filter((item) => {
      if (item.id === "pause") return has("screen") || has("camera");
      if (item.id === "screen") return has("screen");
      if (item.id === "camera") return has("camera");
      if (item.id === "pair") return cameraChoices().length > 1;
      if (item.id === "panel") return cameraChoices().length > 1 && has("screen");
      if (!has("screen") || !has("camera")) return false;
      if (item.id === "pip" || item.id === "popout") return true;
      if (layoutName() === layouts[0].id) return item.id === "stack";
      return item.id !== "stack";
    })
    .map(
      (item) => `<button class="choice ${item.id === sceneId() ? "active" : ""}" data-scene="${item.id}"
    aria-label="${item.label}" title="${item.label}"><span class="picture ${item.id} ${layoutName() === portraitLayout ? "stacked" : ""}"><i></i><b></b></span>
    <span>${item.label}</span></button>`,
    )
    .join("");
}
async function preset({ id, layout = layoutName() }) {
  if (layout === layouts[0].id && ["right", "side", "split"].includes(id)) id = "stack";
  if (layout !== layouts[0].id && id === "stack") id = "side";
  const item = scenes.find((scene) => scene.id === id);
  const result = await engine({ command: "applyPreset", preset: item.preset, layout });
  if (id === "popout") {
    const source = edit?.scene && layout === layoutName() ? currentScene() : null;
    Object.assign(result, popoutArrangement({ layout, source }));
  }
  if (id === "pair" || id === "panel") {
    Object.assign(result, cameraTiles({ layout, withScreen: id === "panel", ...outputRatios() }));
  }
  return result;
}
async function chooseScene({ id, layout = layoutName() }) {
  const token = opening;
  if (page() === "capture" && layout === layoutName() && id !== "pause") {
    const missing = (
      id === "pair" ? ["camera"] : ["camera", "screen"].includes(id) ? [id] : ["screen", "camera"]
    ).find((key) => !capture[key]);
    if (missing) return pickInput(missing);
  }
  if (
    page() === "capture" &&
    layout !== layoutName() &&
    !["camera", "screen", "pause", "pair", "panel"].includes(id)
  )
    id = prefs.combined?.[layout] || combined(layout);
  const next = await preset({
    id: id === "pause" && !has("screen") && has("camera") ? "camera" : id,
    layout,
  });
  if (token !== opening || recording || busy) return;
  if (
    page() === "editor" &&
    id !== "pause" &&
    !Object.keys(videoNames).some((key) => next[key + "Enabled"] && !isHidden(key))
  )
    return notify("Show the hidden source track before choosing this scene.");
  if (page() === "capture" && !["camera", "screen", "pause", "pair", "panel"].includes(id)) {
    (prefs.combined ||= {})[layout] = id;
  }
  change(() => {
    if (layout !== layoutName()) {
      const edge = Math.min(edit.scene.canvasWidth, edit.scene.canvasHeight);
      Object.assign(edit.scene, canvasSize({ edge, layout }));
    }
    const target =
      edit.extras.segments.filter((section) => section.time <= position).at(-1)?.layout || edit.scene;
    const control = target === edit.scene ? edit.extras : target;
    control.pauseMessage = id === "pause" ? activePause() || prefs.pauseMessage || pauseTitle : "";
    Object.assign(control, angles());
    if (id === "popout") setCameraCutout(false);
    Object.assign(target, extractLayout(next));
  });
  if (page() === "capture") captureChrome();
  else editor();
}
function cameraCutout() {
  return selectedSection()?.layout.cameraCutoutEnabled ?? !!edit.extras.cameraCutoutEnabled;
}
function setCameraCutout(enabled) {
  const part = selectedSection();
  if (!part) {
    for (const segment of edit.extras.segments)
      segment.layout.cameraCutoutEnabled ??= !!edit.extras.cameraCutoutEnabled;
  }
  (part?.layout || edit.extras).cameraCutoutEnabled = enabled;
}
function bindChoices() {
  all("[data-scene]").forEach(
    (button) => (button.onclick = () => chooseScene({ id: button.dataset.scene }).catch(failure)),
  );
  all("[data-format]").forEach((button) => (button.onclick = () => selectOutput(button.dataset.format)));
}
function formatOptions() {
  return segment({ key: "format", values: layouts, value: layoutName() });
}
function applyCaptureQuality() {
  const quality = recordingQuality();
  Object.assign(edit.scene, canvasSize({ edge: quality.edge, layout: layoutName() }));
  capture.fps = config().exportFps = quality.fps;
  config().exportHeight = 0;
  edit.extras.recordingQuality = quality;
  edit.extras.exportRecipe = {
    preset: "custom",
    quality: "high",
    videoBitrate: quality.videoBitrate,
    format: quality.format,
    audioQuality: quality.audioQuality,
  };
}
function capturePayload() {
  return {
    ...capture,
    monitorRecording: monitorRecording(),
    liveNotes: listensLive(),
    readsScreen: readsLiveScreen(),
    includesRecorderUI: prefs.includesRecorderUI === true,
    screenBitrate: recordingQuality().screenBitrate,
    cameraFloor: recordingQuality().cameraFloor,
    cameraScale: recordingQuality().cameraScale,
    extraMicrophoneIds: secondaryInputs("mic"),
    extraCameraIds: secondaryInputs("camera"),
    scene: edit.scene,
    extras: edit.extras,
    display: init.devices.screen.find((device) => device.id === capture.screen),
  };
}
async function newRecording({ reload = false } = {}) {
  if (busy || recording || (page() === "capture" && !reload)) return;
  busy = true;
  if (page() !== "capture") previousPage = page();
  try {
    await leave();
    init.devices = await native({ cmd: "devices" });
    if (phoneCamera.status?.paired) await phoneRequest({ action: "state" });
    phoneDeviceList();
    init.devices.screen = init.devices.screen.filter((source) => !source.isArea);
    capture = { fps: prefs.fps || 30 };
    for (const [key, items] of Object.entries(init.devices)) {
      const selected = prefs.devices?.[key];
      const available = items.find((item) => item.id === selected);
      capture[key] =
        items[0]?.id === "portal"
          ? ""
          : (available?.id ?? (selected === undefined && key === "mic" ? items[0]?.id || "" : ""));
    }
    const layout = prefs.layout || layouts[0].id;
    const scene = copy(prefs.scene || (await preset({ id: combined(layout), layout })));
    if (!prefs.scene)
      Object.assign(scene, {
        canvasPadding: 0,
        screenCornerRadius: 0,
        screenShadowEnabled: false,
        cameraShadowEnabled: false,
      });
    edit = { scene, extras: copy(baseExtras), cuts: [] };
    edit.extras.cursor.visible = prefs.includeCursor !== false;
    Object.assign(edit.extras, prefs.cameraAngles || {});
    if (prefs.cameraGrades) edit.extras.cameraGrades = copy(prefs.cameraGrades);
    edit.extras.cameraCutoutEnabled = !!prefs.cameraCutoutEnabled;
    if (prefs.hideToolbar)
      edit.extras.browserPrivacy = {
        options: { enabled: true, bookmarks: false, extraHeight: 0 },
        samples: [],
      };
    for (const id of ["microphoneVolume", "systemAudioVolume"]) edit.extras[id] = prefs[id] ?? 1;
    edit.extras.backdrop = prefs.backdrop || "black";
    edit.extras.backgroundAnimated = !!prefs.backgroundAnimated;
    edit.scene.renderSettings = { ...defaults, ...scene.renderSettings, exportFps: capture.fps };
    applyCaptureQuality();
    position = 0;
    layer = "layout";
    setPage("capture");
    normalizeAngles();
    await syncScene(!!prefs.scene);
    captureChrome();
    preview();
  } finally {
    busy = false;
  }
}
async function syncScene(preserve = false) {
  if (!capture.screen && !capture.camera) {
    if (!activePause())
      Object.assign(
        edit.scene,
        extractLayout(await preset({ id: prefs.combined?.[layoutName()] || combined(layoutName()) })),
      );
    return;
  }
  if (cameraChoices().length > 1 && edit.scene.secondCameraEnabled) return;
  if (preserve && capture.screen && capture.camera) return;
  const id = capture.screen
    ? capture.camera
      ? ["camera", "screen"].includes(sceneId())
        ? prefs.combined?.[layoutName()] || combined(layoutName())
        : sceneId()
      : "screen"
    : "camera";
  if (!activePause() && id !== sceneId()) Object.assign(edit.scene, extractLayout(await preset({ id })));
}
function pickInput(id) {
  const selector = $(id);
  const items = init.devices[id];
  const choose = (item) => {
    selector.value = item.id;
    selector.dispatchEvent(new Event("change"));
  };
  if (items.length === 1 && items[0].id === "portal") return choose(items[0]);
  const title = id === "screen" ? "Choose screen or window" : "Choose a camera";
  pickSource({ title, items, symbol: id, current: capture[id], choose });
}
function pickSource({ title, items, symbol, current, choose }) {
  modal(`<div class="stack sourceChoice"><h2>${title}</h2>
    ${items.length > 6 ? '<input id="sourceFilter" type="search" placeholder="Search sources" aria-label="Search sources">' : ""}
    <div class="column" id="sourceItems"></div></div><div class="actions"><button data-close>Cancel</button></div>`);
  function rows(search) {
    const matches = items.filter((item) => item.label.toLowerCase().includes(search.toLowerCase()));
    $("sourceItems").innerHTML =
      matches
        .map((item, index) => {
          const isWindow = item.isWindow || item.id.startsWith("window:");
          const glyph = isWindow ? "window" : item.isArea ? "crop" : symbol;
          const size = item.width && item.height ? item.width + " × " + item.height : "";
          return `<button data-source="${index}" class="${current === item.id ? "selected" : ""}" title="${esc(item.label)}">
        ${icon(glyph)}<span class="ellipsis grow">${esc(item.label)}</span><small>${size}</small></button>`;
        })
        .join("") || "<p>No sources found.</p>";
    all("[data-source]").forEach(
      (button) =>
        (button.onclick = () => {
          $("sheet").close();
          choose(matches[Number(button.dataset.source)]);
        }),
    );
  }
  rows("");
  if ($("sourceFilter")) {
    $("sourceFilter").oninput = (event) => rows(event.target.value);
    $("sourceFilter").focus();
  }
}
function inputs() {
  const labels = { screen: "Screen", camera: "Camera", mic: "Microphone", systemAudio: "System audio" };
  const volumes = { mic: "microphoneVolume", systemAudio: "systemAudioVolume" };
  const previous = (prefs.lastDevices ||= {});
  $("left").innerHTML =
    Object.entries(labels)
      .map(([id, label]) => {
        const audio = volumes[id];
        const available = init.devices[id].length > 0;
        const enabled = !!capture[id];
        const visible = enabled && edit.scene[id + "Enabled"] && !activePause();
        const title = audio ? (enabled ? "Mute" : "Unmute") : visible ? "Hide" : "Show";
        const values = [
          { id: "", label: !available ? "Unavailable" : audio ? "Muted" : "Select…" },
          ...init.devices[id].map((item) =>
            item.id === "portal" && enabled
              ? { ...item, label: capture.portalWindow ? "Selected window" : "Selected screen" }
              : item,
          ),
        ];
        const volume = audio && enabled ? edit.extras[audio] : null;
        return `<div class="field device"><div class="line"><label for="${id}">${secondaryTitle({ key: id, label })}<i class="indicator ${enabled ? "active" : ""}"></i></label>
          <div class="row">${id === "camera" ? tool({ id: "pairCamera", glyph: "phone", label: "iPhone Camera" }) : ""}${extraInputButton(id)}<button id="enable${id}" class="quiet" ${!audio && !enabled ? "hidden" : ""} ${available ? "" : "disabled"}
          title="${audio ? title : visible ? "Hide in this scene without turning off capture" : "Show in this scene"}" aria-label="${title} ${label.toLowerCase()}">${title}</button>
          ${audio || !enabled ? "" : tool({ id: "configure" + id, glyph: "tune", label: label + " settings" })}</div></div>
          <div class="devicePicker" ${id === "systemAudio" && !enabled ? "hidden" : ""}><span>${icon(audio && id !== "mic" ? "audio" : id)}</span>
          ${picker({ id, label, values, value: capture[id] })}</div>
          ${id === "systemAudio" && !enabled ? `<small>${available ? "Muted · app sound isn’t recorded" : "No audio output available"}</small>` : ""}
          ${
            id === "screen" && enabled
              ? `<div class="line areaActions"><button class="quiet" id="setRegion">${icon("crop")}${capture.region ? capture.region.width + " × " + capture.region.height : "Select area…"}</button>
              ${capture.region ? '<button id="resetRegion" class="quiet">Full source</button>' : ""}</div>`
              : ""
          }
          ${
            volume === null
              ? ""
              : `<label class="row level"><input id="${audio}" type="range" min="0" max="200" value="${Math.round(volume * 100)}" aria-label="${label} volume"
            style="--pct:${volume * 50}%"><output>${Math.round(volume * 100)}%</output></label>`
          }
          ${
            id === "screen" && capture.screen === "portal"
              ? `<div class="column portalControls">
            <div class="line"><button class="quiet" id="changePortal">Change source…</button>
              ${!capture.portalWindow && enabledPreview() ? tool({ id: "resamplePortal", glyph: "refresh", label: "Refresh screen snapshot" }) : ""}</div>
            ${!capture.portalWindow && enabledPreview() ? "<small>Screen snapshot · recording is live</small>" : ""}
            ${!capture.portalWindow && init.waylandControls && !prefs.includesRecorderUI ? "<small>Open BlitzRecorder again to pause or stop.</small>" : ""}
          </div>`
              : ""
          }
          ${id === "screen" && recordingWindowSource() ? `<div class="followSwitch">${followSwitch("followActive")}</div>` : ""}
          ${id === "camera" && enabled ? cameraDisclosure(0) : ""}
          </div>${extraInputRows(id)}`;
      })
      .join("") +
    `<div class="grow"></div><button id="rescan" class="quiet">${icon("refresh")}Refresh devices</button>
    <div class="liveControl">${previewSwitch()}<small>${enabledPreview() ? "On" : "Off"} · Ctrl L</small></div>`;
  bindFollowSwitch("followActive");
  click({ id: "pairCamera", run: () => openPhoneSettings(false) });
  bindExtraInputs();
  bindCameraSettings();
  async function setInput({ key, value, refresh = false }) {
    if (key === "screen" && value === "portal") {
      clearTimeout(previewTimer);
      const ticket = opening;
      lockCapture(true);
      try {
        const selection = await native({ cmd: "portalScreen", refresh });
        if (ticket !== opening || page() !== "capture") return;
        capture.portalWindow = selection.window;
        if (!refresh) delete capture.region;
      } catch (error) {
        if (ticket === opening) {
          $("screen").value = capture.screen;
          preview();
        }
        throw error;
      } finally {
        if (!recording) lockCapture(false);
      }
    }
    if (capture[key]) previous[key] = capture[key];
    if (key === "screen" && capture[key] !== value) delete capture.region;
    if (value && secondaryInputs(key).includes(value)) {
      prefs.extraDevices[key] = secondaryInputs(key).map((id) => (id === value ? capture[key] : id));
    }
    capture[key] = value;
    if (key === "camera") normalizeAngles();
    if (value) previous[key] = value;
    prefs.devices = Object.fromEntries(Object.keys(labels).map((name) => [name, capture[name]]));
    await syncScene();
    layer = "layout";
    captureChrome();
    preview();
  }
  for (const key of Object.keys(labels)) {
    $(key).disabled = !init.devices[key].length;
    $(key).onchange = (e) => setInput({ key, value: e.target.value }).catch(failure);
    click({
      id: "enable" + key,
      run: () => {
        if (capture[key] && !volumes[key]) {
          const other = key === "camera" ? "screen" : "camera";
          if (activePause()) return chooseScene({ id: key });
          if (!edit.scene[key + "Enabled"])
            return chooseScene({
              id: capture[other] ? prefs.combined?.[layoutName()] || combined(layoutName()) : key,
            });
          if (!capture[other] || !edit.scene[other + "Enabled"]) return chooseScene({ id: "pause" });
          return chooseScene({ id: other });
        }
        const remembered =
          init.devices[key].find((item) => item.id === previous[key]) || init.devices[key][0];
        if (!capture[key] && !previous[key] && init.devices[key].length > 1 && !volumes[key])
          return pickInput(key);
        return setInput({ key, value: capture[key] ? "" : remembered.id });
      },
    });
    const gain = volumes[key];
    if (!gain) {
      if (!capture[key]) continue;
      click({
        id: "configure" + key,
        run: () => {
          captureInspector = true;
          layer = key;
          captureChrome();
        },
      });
    } else if ($(gain)) {
      const field = $(gain);
      field.oninput = () => {
        prefs[gain] = edit.extras[gain] = Number(field.value) / 100;
        field.style.setProperty("--pct", Number(field.value) / 2 + "%");
        field.nextElementSibling.value = field.value + "%";
      };
      field.onchange = storePrefs;
    }
  }
  if ($("changePortal"))
    click({ id: "changePortal", run: () => setInput({ key: "screen", value: "portal" }) });
  if ($("resamplePortal"))
    click({ id: "resamplePortal", run: () => setInput({ key: "screen", value: "portal", refresh: true }) });
  if ($("setRegion")) click({ id: "setRegion", run: chooseRecordingArea });
  if ($("resetRegion"))
    click({
      id: "resetRegion",
      run: () => {
        delete capture.region;
        captureChrome();
        preview();
      },
    });
  click({
    id: "rescan",
    run: async () => {
      init.devices = await native({ cmd: "devices" });
      if (phoneCamera.status?.paired) await phoneRequest({ action: "state" });
      phoneDeviceList();
      init.devices.screen = init.devices.screen.filter((source) => !source.isArea);
      for (const key of Object.keys(labels)) {
        if (!init.devices[key].some((item) => item.id === capture[key])) capture[key] = "";
      }
      if (!capture.screen) delete capture.region;
      normalizeAngles();
      await syncScene();
      captureChrome();
      preview();
    },
  });
  bindPreview();
}
function captureChrome() {
  const ready = !!(capture.screen || capture.camera);
  const layout = layouts.find(({ id }) => id === layoutName());
  $("toolbar").innerHTML =
    `<div class="row studioLabel"><h3>Studio</h3>${previousPage === "editor" ? tool({ id: "back", glyph: "back", label: "Back to editor" }) : ""}</div>
    <div class="captureConfig row"><div class="formatPicker">${icon(layout.icon)}
      ${picker({ id: "canvasSize", label: "Canvas aspect ratio", value: layout.id, values: layouts.map(({ id }) => ({ id, label: id.split(" ").at(-1) })) })}</div>
      <span class="divider"></span>${picker({ id: "resolution", label: "Recording resolution", value: recordingQuality().edge, values: resolutions })}${picker(
        {
          id: "fps",
          label: "Recording frame rate",
          value: capture.fps,
          values: [24, 30, 60].map((id) => ({ id, label: id + " fps" })),
        },
      )}${!ready ? '<span class="warning">No screen or window picked</span>' : ""}</div>
    ${studioActions()}`;
  bindStudioActions();
  $("canvasSize").onchange = (event) =>
    chooseScene({ id: sceneId(), layout: event.target.value }).catch(failure);
  inputs();
  $("dock").innerHTML = `<div class="capsule row"><div id="scenes">${sceneChoices(true)}</div>
    <button id="record" class="record"><i></i>Record</button></div>`;
  $("record").disabled = !capture.screen && !capture.camera;
  $("record").title = !ready
    ? "Choose a screen or camera first"
    : !init.canStopGlobally
      ? "Record"
      : `Record · ${init.desktopKeys?.stop || "Ctrl Shift R"} to stop from any window`;
  for (const key of ["fps", "resolution"])
    $(key).onchange = () => {
      prefs[key] = Number($(key).value);
      applyCaptureQuality();
      storePrefs();
      preview();
    };
  if ($("back")) click({ id: "back", run: () => openEditor(lastProject) });
  click({
    id: "layers",
    run: () => {
      captureInspector = !captureInspector;
      captureChrome();
    },
  });
  click({ id: "record", run: record });
  $("inspector").hidden = !captureInspector;
  nav();
  if (captureInspector) inspector();
  bindChoices();
  fitStage();
}
function emptyCanvas() {
  const stage = $("unpicked");
  stage.hidden = false;
  stage.replaceChildren();
  if (activePause()) {
    updateTitles();
    return;
  }
  const scene = currentScene();
  for (const key of ["screen", "camera"]) {
    if (!scene[key + "Enabled"]) continue;
    const frame = scene[key + "Frame"];
    const available = !!init.devices[key].length;
    const isScreen = key === "screen";
    const title = isScreen
      ? available
        ? "No screen chosen"
        : "No screen available"
      : available
        ? "No camera chosen"
        : "No camera available";
    const text = isScreen ? "Choose screen or window" : "Choose camera";
    const section = document.createElement("div");
    section.className = "missing " + key;
    Object.assign(section.style, {
      left: frame.x * 100 + "%",
      top: frame.y * 100 + "%",
      width: frame.width * 100 + "%",
      height: frame.height * 100 + "%",
    });
    section.innerHTML = `<div>${icon(key)}<strong>${title}</strong>
      ${available ? `<button id="choose${key}">${icon(key)} ${text}</button>` : ""}</div>`;
    stage.append(section);
    if (available) click({ id: "choose" + key, run: () => pickInput(key) });
  }
}
function preview() {
  clearTimeout(previewTimer);
  prefs.scene = copy(edit.scene);
  prefs.cameraAngles = angles();
  if (edit.extras.cameraGrades) prefs.cameraGrades = copy(edit.extras.cameraGrades);
  prefs.cameraCutoutEnabled = !!edit.extras.cameraCutoutEnabled;
  prefs.layout = layoutName();
  prefs.backdrop = edit.extras.backdrop;
  prefs.backgroundAnimated = !!edit.extras.backgroundAnimated;
  storePrefs();
  fitStage();
  $("unpicked").hidden = true;
  if (!capture.screen && !capture.camera) {
    native({ cmd: "stopPreview", keepSource: capture.screen === "portal" });
    $("frame").hidden = $("placement").hidden = true;
    $("titles").replaceChildren();
    $("placeholder").replaceChildren();
    emptyCanvas();
    return;
  }
  if (!enabledPreview()) {
    native({ cmd: "stopPreview", keepSource: capture.screen === "portal" });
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
    if (busy || recording || pickingArea || page() !== "capture") return;
    try {
      await native({ cmd: "startPreview", ...capturePayload() });
    } catch (error) {
      placeholder({ glyph: "screen", title: "Preview unavailable", detail: error.message });
    }
  }, 110);
}
function lockCapture(locked) {
  for (const id of ["left", "inspector", "toolbar", "placement", "nav", "sidebar", "paneDivider"])
    $(id).inert = locked;
}
let cancelCountdown = false;
async function record() {
  if (busy || recording) return;
  busy = true;
  lockCapture(true);
  clearTimeout(toastTimer);
  $("toast").hidden = true;
  cancelCountdown = false;
  clearTimeout(previewTimer);
  try {
    if (init.shortcutPortal && prefs.portalShortcuts) {
      $("dock").textContent = "Connecting desktop shortcuts…";
      try {
        const binding = await native({ cmd: "portalShortcuts", enable: true, arm: true });
        applyDesktopKeys(binding.shortcuts);
      } catch (error) {
        applyDesktopKeys({});
        notify(error.message);
      }
    }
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
    const available = monitorRecording();
    const started = await startDesktopCapture();
    await startCallNotes(started);
    recording = true;
    paused = false;
    $("titles").replaceChildren();
    $("unpicked").hidden = true;
    $("placement").hidden = true;
    startWindowWatch();
    $("dock").innerHTML = recordingDock();
    bindRecordingControls();
    if (phoneCamera.active) recordingPhoneHUD();
    let liveSelection = angles();
    let liveLayout = {
      ...extractLayout(currentScene()),
      ...liveSelection,
      pauseMessage: activePause() || "",
    };
    beginRecordingPreview({ available, layout: liveLayout });
    if ($("switchAngle"))
      click({
        id: "switchAngle",
        run: async () => {
          const feeds = cameraChoices();
          const index = feeds.findIndex((feed) => feed.id === liveSelection.cameraAngle);
          const value = feeds[(index + 1) % feeds.length].id;
          const next = switchAngle({ selection: liveSelection, key: "cameraAngle", value });
          await recordScene({ layout: { ...liveLayout, ...next }, transition: null });
          liveLayout = { ...liveLayout, ...next };
          liveSelection = next;
          if ($("switchAngle")) $("switchAngle").textContent = String(value);
        },
      });
    all("#scenes [data-scene]").forEach(
      (button) =>
        (button.onclick = async () => {
          const id = button.dataset.scene;
          const next = await preset({ id: id === "pause" && !has("screen") ? "camera" : id });
          const layout = {
            ...extractLayout(next),
            ...liveSelection,
            pauseMessage: id === "pause" ? prefs.pauseMessage || pauseTitle : "",
          };
          await recordScene({ layout, transition: { curve: "easeInOut", duration: 0.35 } });
          liveLayout = layout;
          all("#scenes [data-scene]").forEach((item) => {
            item.classList.toggle("active", button === item);
            item.setAttribute("aria-pressed", String(item === button));
          });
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
        if (phoneCamera.active) await phoneRequest({ action: "pause", paused }).catch(failure);
        showPauseState();
        await refreshRecordingPreview();
      },
    });
    click({ id: "stop", run: stopRecording });
  } catch (error) {
    captureChrome();
    preview();
    throw error;
  } finally {
    if (!recording && init.shortcutPortal && prefs.portalShortcuts)
      await native({ cmd: "portalShortcuts", enable: false }).catch(failure);
    busy = false;
    lockCapture(recording);
  }
}
async function stopRecording() {
  if (!recording || busy) return;
  busy = true;
  windowWatch = null;
  $("dock").textContent = "Saving recording…";
  try {
    const { takeDir } = await stopDesktopCapture();
    recording = busy = false;
    showStudioRecording();
    showControlsInPage("window");
    lockCapture(false);
    filter = "";
    await assignFolder(takeDir).catch(failure);
    library = (await engine({ command: "desktopLibrary", root: init.outputRoot })).items;
    await openEditor({ directory: takeDir });
    if (pathKey(take?.directory) === pathKey(takeDir)) enqueueAutomaticSpeech();
  } catch (error) {
    recording = busy = false;
    showStudioRecording();
    showControlsInPage("window");
    lockCapture(false);
    captureChrome();
    preview();
    throw error;
  }
}
