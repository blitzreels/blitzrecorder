"use strict";

const names = {
  layout: "Layout",
  screen: "Screen",
  camera: "Camera",
  secondCamera: "Second camera",
  color: "Color",
  background: "Background",
  motion: "Motion",
  text: "Text",
  cleanup: "Cleanup",
  audio: "Audio",
  privacy: "Privacy",
};
const tools = ["layout", "motion", "text", "cleanup", "audio", "privacy"];
const magnification = () => ({ subtle: 1.4, medium: 1.7, strong: 2.2 })[edit.extras.strength];
function zoomEvents() {
  if (!edit.extras.zoomEnabled) return [];
  const events = [
    ...edit.extras.manualZoom,
    ...(config().autoZoom ? clicks.map((event) => ({ ...event, targetScale: magnification() })) : []),
  ];
  return events.sort((a, b) => a.startTime - b.startTime);
}
function payload() {
  return { ...project(), ...edit, zoomEvents: zoomEvents() };
}
function save() {
  if (audition) endAudition().catch(failure);
  synchronizeVoice();
  const data = copy(payload());
  const source = metadata;
  const token = opening;
  saved = saved
    .catch(() => {})
    .then(async () => {
      const result = await native({ cmd: "saveEdit", ...data, baseRevision: source.editRevision });
      source.editRevision = result.editRevision;
      if (token === opening) {
        map = result;
        refreshCaptions().catch(failure);
        if (page() === "editor") timeline();
      }
    })
    .catch((error) => {
      failure(Error("Edit was not saved. " + error.message));
      if (token === opening) $("toast").setAttribute("role", "alert");
      throw error;
    });
  return saved;
}
function change(apply) {
  clearTimeout(colorPreviewTimer);
  compareOriginal = false;
  clearLookPreview(false);
  if (page() === "capture") {
    apply();
    preview();
    return;
  }
  historyBack.push(copy(edit));
  if (historyBack.length > 80) historyBack.shift();
  historyForward.length = 0;
  apply();
  geometryFrame = null;
  fitStage();
  updatePosition();
  save();
}
function undo(redo = false) {
  clearTimeout(colorPreviewTimer);
  compareOriginal = false;
  geometryFrame = null;
  clearMaskGesture();
  const from = redo ? historyForward : historyBack;
  if (!from.length) return;
  (redo ? historyBack : historyForward).push(copy(edit));
  edit = from.pop();
  editor();
  save();
}
function editor() {
  $("toolbar").innerHTML = `
    <span class="title ellipsis" title="${esc(take.title)}"><span>${esc(take.title)}</span></span>${formatOptions()}
    <button id="focus" class="bare ${focusMode ? "on" : ""}" title="Focus" aria-label="Focus">${icon("focus")}<span class="compact">Focus</span></button>
    ${tool({ id: "undo", glyph: "undo", label: "Undo" })}${tool({ id: "redo", glyph: "redo", label: "Redo" })}
    <button id="ai" title="Ask AI about this recording">${icon("ai")}AI${icon("down")}</button>
    <button id="share" class="big" title="Share a watch link">${icon("link")}Share</button>
    <button id="export" class="accent big">${icon("export")}Export</button>`;
  click({ id: "undo", run: () => undo() });
  click({ id: "redo", run: () => undo(true) });
  click({
    id: "focus",
    run: () => {
      focusMode = !focusMode;
      $("inspector").hidden = focusMode;
      $("tools").hidden = focusMode;
      nav();
      $("focus").classList.toggle("on", focusMode);
    },
  });
  click({ id: "ai", run: projectPrompt });
  click({ id: "share", run: () => shareSheet() });
  click({ id: "export", run: exportSheet });
  $("tools").innerHTML = tools
    .map(
      (key) => `<button class="tool ${tab === key ? "active" : ""}" data-tab="${key}">
    ${icon(key)}${names[key]}</button>`,
    )
    .join("");
  all("[data-tab]").forEach(
    (button) =>
      (button.onclick = () => {
        const leaving = tab === "cleanup" && button.dataset.tab !== "cleanup";
        if (leaving) endAudition().catch(failure);
        restoreColor();
        if (button.dataset.tab === "layout") layoutPane = "layout";
        if (button.dataset.tab === "text") textPane = "text";
        tab = button.dataset.tab;
        if (placedChoice && tab !== (placedChoice.kind === "mask" ? "privacy" : "text")) {
          placedChoice = null;
          showRange();
        }
        if (leaving) timeline();
        $("inspector").scrollTop = 0;
        all("[data-tab]").forEach((item) => item.classList.toggle("active", item === button));
        inspector();
      }),
  );
  inspector();
  timeline();
  fitStage();
}
function layerList() {
  const layers = [
    "layout",
    ...(has("screen") ? ["screen"] : []),
    ...(has("camera") ? ["camera", "color"] : []),
    "background",
  ];
  const detail = {
    layout: scenes.find((item) => item.id === sceneId()).label,
    screen: edit.scene.screenContentMode,
    camera: edit.scene.cameraContentMode,
    color: "",
    background: currentBackground().label,
  };
  return `<div class="layer"><small>Layers in ${esc(detail.layout)}</small>${layers
    .map(
      (key) =>
        `<button class="navrow ${layer === key ? "active" : ""}" data-layer="${key}">${icon(key)}${names[key]}
      <small>${esc(detail[key])}</small></button>`,
    )
    .join("")}</div>`;
}
const sections = (...content) =>
  content
    .filter(Boolean)
    .map((block) => `<section>${block}</section>`)
    .join("");
function choices({ key, values, value }) {
  return segment({
    key,
    values: values.map((id) => ({ id, label: id[0].toUpperCase() + id.slice(1) })),
    value,
  });
}
function splitDetails() {
  const scene = currentScene(),
    id = sceneId();
  if (!scene.screenEnabled || !scene.cameraEnabled || scene.secondCameraEnabled || activePause()) return null;
  const camera = scene.cameraFrame,
    screen = scene.screenFrame;
  if (id === "stack" || (id === "popout" && camera.width >= 0.999 && screen.height <= 0.75)) {
    const headroom =
      id === "popout" ? Math.min(0.45, Math.max(0.1, 1 - (1 - screen.height) / camera.height)) : 0;
    return { stacked: true, cameraFirst: camera.y < screen.y, screenHeight: screen.height, headroom };
  }
  if (["split", "side", "right"].includes(id))
    return { stacked: false, cameraFirst: camera.x < screen.x, cameraWidth: camera.width };
  return null;
}
function arrangementFields() {
  const split = splitDetails();
  if (!split) return "";
  const { stacked, cameraFirst, screenHeight, headroom, cameraWidth } = split;
  const options = headroom
    ? ""
    : segment({
        key: "camera-order",
        values: [
          { id: "first", label: stacked ? "Camera above" : "Camera left" },
          { id: "last", label: stacked ? "Camera below" : "Camera right" },
        ],
        value: cameraFirst ? "first" : "last",
      });
  const main = stacked
    ? slider({
        id: "screenHeight",
        label: "Screen",
        min: 30,
        max: 75,
        value: Math.round(screenHeight * 100),
        unit: "%",
      })
    : slider({
        id: "cameraWidth",
        label: "Camera width",
        min: 20,
        max: 60,
        value: Math.round(cameraWidth * 100),
        unit: "%",
      });
  return (
    options +
    main +
    (headroom
      ? slider({
          id: "headroom",
          label: "Pop out height",
          min: 10,
          max: 45,
          value: Math.round(headroom * 100),
          unit: "%",
        })
      : "")
  );
}
function bindArrangement() {
  const update = (patch) => {
    const split = splitDetails();
    if (!split) return;
    const values = { ...split, ...patch };
    change(() => applyLayerEdit(split.stacked ? stackedArrangement(values) : sideArrangement(values)));
    inspector();
  };
  for (const id of ["cameraWidth", "screenHeight", "headroom"]) {
    if ($(id)) $(id).onchange = ({ target }) => update({ [id]: Number(target.value) / 100 });
  }
  for (const button of all("[data-camera-order]"))
    button.onclick = () => update({ cameraFirst: button.dataset.cameraOrder === "first" });
  if ($("removeBackground"))
    $("removeBackground").onclick = () => {
      change(() => {
        const enable = !cameraCutout();
        if (enable) applyLayerEdit({ cameraShape: "rectangle" });
        setCameraCutout(enable);
      });
      inspector();
    };
}
function musicPanel() {
  const song = edit.extras.music;
  const title = `<h3>Background music</h3>`;
  if (!song) return title + `<button id="addMusic">${icon("plus")}Add music…</button>`;
  return (
    title +
    `<div class="row">${icon("music")}<b class="ellipsis" title="${esc(song.title)}">${esc(song.title)}</b></div>
    ${
      song.missing
        ? "<p>This track is missing. Choose it again or remove it.</p>"
        : slider({ id: "musicVolume", label: "Volume", max: 100, value: song.volume * 100, unit: "%" })
    }
    <div class="row">
      ${song.missing ? "" : `<button id="muteMusic">${song.muted ? "Unmute" : "Mute"}</button>`}
      <button id="addMusic">Replace…</button><button id="removeMusic" class="quiet">Remove</button>
    </div>`
  );
}
function updateMusic(track) {
  change(() => {
    edit.extras.musicChanged = true;
    if (track) edit.extras.music = track;
    else delete edit.extras.music;
  });
  inspector();
}
async function addMusic() {
  if (busy) return;
  if (playing) await togglePlay();
  const button = $("addMusic");
  busy = true;
  button.disabled = true;
  const text = button.innerHTML;
  button.textContent = "Adding music…";
  try {
    await saved;
    const token = opening;
    const track = await native({ cmd: "importMusic", ...project() });
    if (track.file && token === opening && page() === "editor") updateMusic(track);
  } finally {
    busy = false;
    button.disabled = false;
    button.innerHTML = text;
  }
}
const transitionOptions = [
  { id: "linear", label: "Cut", duration: 0 },
  { id: "quick", label: "Quick", duration: 0.2 },
  { id: "easeInOut", label: "Smooth", duration: 0.35 },
  { id: "glide", label: "Glide", duration: 0.55 },
];
function transitionSection() {
  const part = selectedSection();
  if (!part) return "";
  const time = part.transition?.duration || 0;
  const detail = time ? Math.round(time * 1000) + " ms" : "Instant";
  return `<div class="line"><h3>Transition</h3><small class="grow">${detail}</small>
    <button class="quiet" id="replayTransition">${icon("refresh")}Replay</button></div>
    ${segment({ key: "transition", values: transitionOptions, value: time ? part.transition.curve : "linear" })}`;
}
function bindTransition() {
  const part = selectedSection();
  if (!part || !$("replayTransition")) return;
  const start = part.time;
  all("[data-transition]").forEach((button) => clickTransition(button));
  function clickTransition(button) {
    button.onclick = async () => {
      try {
        if (playing) await togglePlay();
        if (selectedSection() !== part) return;
        const choice = transitionOptions.find((item) => item.id === button.dataset.transition);
        const end = edit.extras.segments.find((item) => item.time > start)?.time ?? duration;
        change(() => {
          part.transition = {
            curve: choice.id,
            duration: Math.min(choice.duration, Math.max(0, end - start)),
          };
        });
        inspector();
      } catch (error) {
        failure(error);
      }
    };
  }
  click({
    id: "replayTransition",
    run: async () => {
      if (playing) await togglePlay();
      await saved;
      await seek(Math.max(0, start - 0.25));
      await togglePlay();
    },
  });
}
function inspector() {
  clearLookPreview(true);
  const target = $("inspector");
  const isCapture = page() === "capture";
  const layoutTabs = !isCapture && tab === "layout" && has("camera");
  const textTabs = !isCapture && tab === "text";
  const active = isCapture ? layer : layoutTabs ? layoutPane : textTabs ? textPane : tab;
  const scene = edit.scene,
    current = currentScene(),
    extras = edit.extras;
  const controls = [];
  const bindings = [];
  function range({
    key,
    id = key,
    label,
    min,
    max,
    step = 1,
    unit = "",
    scale = 1,
    object = scene,
    point = null,
  }) {
    const scoped = object === scene && canvasKeys.includes(key);
    controls.push({ key, id, object, scale, scoped, point });
    const value = (scoped ? current : object)[key] * scale;
    return slider({ id, label, min, max: Math.max(max, value), step, unit, value });
  }
  function sw({ key, label, object = scene }) {
    const scoped = object === scene && canvasKeys.includes(key);
    const on = (scoped ? current : object)[key];
    bindings.push({ key, object, on, scoped });
    return toggle({ id: key, label, on });
  }
  function sourceBlock(key) {
    const second = key === "secondCamera";
    if (second ? !current.secondCameraEnabled : !has(key)) return "";
    const mode = sourceKey(key) + "ContentMode";
    const crop = cropValues({ scene: current, key });
    const canAdjust = canPlace({ scene: current, key }) && !activePause();
    const actions = `<div class="row frameActions">
      <button id="frame${key}" ${canAdjust ? "" : "disabled"}>${icon("focus")}Adjust frame</button>
      ${!isCapture ? `<button id="crop${key}" title="Crop ${esc(names[key])} for this segment" ${canAdjust ? "" : "disabled"}>${icon("crop")}Crop</button>` : ""}
    </div>`;
    if (second) return `<h3>${names[key]}</h3>${actions}`;
    const canRaise =
      has("camera") &&
      has("screen") &&
      current.cameraEnabled &&
      current.screenEnabled &&
      current.layerOrder.at(-1) !== key;
    return `<div class="line"><h3>${names[key]}</h3><div class="row">
      ${canRaise ? `<button class="quiet" id="raise${key}">Bring to front</button>` : ""}
    </div></div>${actions}${choices({ key: "mode-" + key, values: ["fit", "fill"], value: current[mode] })}
      ${range({ key: key + "CornerRadius", label: "Corners", max: 120, unit: " px" })}
      ${sw({ key: key + "ShadowEnabled", label: "Shadow" })}
      <details class="framing"><summary>Crop &amp; opacity</summary>
      ${["x", "y"]
        .map((axis) => {
          const axisName = axis === "x" ? "horizontal" : "vertical";
          const amount = key + "CropAmount",
            offset = key + "CropPosition";
          return (
            range({
              id: amount + axis,
              key: axis,
              label: "Crop " + axisName,
              max: 85,
              scale: 100,
              object: crop.amount,
              point: amount,
              unit: "%",
            }) +
            range({
              id: offset + axis,
              key: axis,
              label: "Position " + axisName,
              min: -100,
              max: 100,
              scale: 100,
              object: crop.position,
              point: offset,
              unit: "%",
            })
          );
        })
        .join("")}
      ${range({ key: key + "Opacity", label: "Opacity", min: 1, max: 100, scale: 100, unit: "%" })}
      <button id="resetCrop${key}" class="quiet">Reset crop &amp; opacity</button></details>
      ${
        key === "camera" && current.cameraShape !== "popout"
          ? (cameraCutout()
              ? ""
              : toggle({ id: "circle", label: "Circle camera", on: current.cameraShape === "circle" })) +
            toggle({ id: "removeBackground", label: "Remove background", on: cameraCutout() }) +
            (cameraCutout()
              ? "<small>Only the person appears in the video. The original camera track still includes the room.</small>"
              : "")
          : ""
      }`;
  }
  const bg = `<div class="line"><h3>Background</h3><small>${esc(currentBackground().label)}</small></div>
    ${range({ key: "canvasPadding", label: "Spacing", max: 12, scale: 100, step: 0.5, unit: "%" })}
    ${backgroundPalette()}`;
  const grid = `<h3>${isCapture ? "Arrangement" : "Scene layout"}</h3><div class="layouts">${sceneChoices(false)}</div>${arrangementFields()}${anglePicker()}${activePause() ? `<label class="column">Message<input id="pauseMessage" maxlength="160" value="${esc(activePause())}"></label><small>Audio and original video tracks keep recording.</small>` : ""}`;
  let markup;
  if (active === "layout")
    markup = isCapture
      ? sections(grid)
      : sections(
          canvasLookRow(),
          transitionSection(),
          grid,
          bg,
          sourceBlock("screen"),
          sourceBlock("camera"),
          sourceBlock("secondCamera"),
        );
  if (active === "background") markup = sections(bg);
  if (active === "camera" || active === "screen")
    markup = sections((active === "camera" ? anglePicker() : "") + sourceBlock(active));
  if (active === "color") markup = colorSection();
  if (active === "motion") {
    const cursor = extras.cursor;
    const count = zoomCount();
    const enabled = extras.zoomEnabled && count > 0;
    function effect({ id, label, detail, on }) {
      return `<div class="effect row"><span class="mini ${id}"><i></i></span>
        <div class="grow"><strong>${label}</strong><small>${detail}</small></div>
        <button id="${id}" aria-label="${label}" class="switch ${on ? "on" : ""}" role="switch" aria-checked="${on}"></button></div>`;
    }
    const detail =
      count && !enabled
        ? "Off. Your zooms are kept."
        : count
          ? count +
            (count === 1 ? " zoom. Select a point to adjust it." : " zooms. Select a point to adjust it.")
          : clicks.length
            ? "Build zooms from " + clicks.length + " recorded clicks."
            : "Add a zoom at the playhead.";
    const hints = {
      ring: "Mark the target with a fine ring.",
      ripple: "Send two soft waves from the target.",
      halo: "Light up the area around the click.",
    };
    markup = !has("screen")
      ? "<p>No screen track in this recording.</p>"
      : sections(
          zoomPointPanel(),
          `<h3>Zoom</h3>
      ${count || clicks.length ? effect({ id: "screenZoom", label: "Screen zoom", detail, on: enabled }) : "<p>" + detail + "</p>"}
      <div class="column"><small>Strength</small>${choices({ key: "strength", values: ["subtle", "medium", "strong"], value: extras.strength })}</div>
      <div class="motionActions row"><button id="addZoom">${icon("zoom")}Add zoom at playhead</button>
      ${clicks.length ? '<button id="rebuild" class="quiet">Rebuild from clicks</button>' : ""}</div>
      <button id="addPoint" class="quiet">${icon("plus")}Add zoom point</button>
      ${has("camera") && (count || clicks.length) ? effect({ id: "smartCamera", label: "Smart camera", detail: "Move the inset away from zoom targets.", on: extras.smartCamera }) : ""}
      ${(extras.zoomKeyframes ? [] : extras.manualZoom)
        .map(
          (
            event,
            i,
          ) => `<div class="line"><span>${precise(event.startTime)} – ${precise(event.endTime)}</span>
      <button data-removezoom="${i}">Remove</button></div>`,
        )
        .join("")}`,
          playback.hasPointer || playback.hasClicks
            ? `<h3>Cursor</h3>
      ${effect({ id: "visible", label: "Show cursor", detail: "Include the pointer and click effects in the video.", on: cursor.visible })}
      ${playback.hasPointer && cursor.visible ? effect({ id: "smoothed", label: "Smooth movement", detail: "Soften small changes in direction.", on: cursor.smoothed }) : ""}
      ${playback.hasClicks && cursor.visible ? effect({ id: "emphasizesClicks", label: "Emphasize clicks", detail: hints[cursor.effect], on: cursor.emphasizesClicks }) + choices({ key: "effect", values: ["ring", "ripple", "halo"], value: cursor.effect }) : ""}
      ${playback.hasPointer && cursor.visible ? range({ key: "cursorScale", label: "Cursor size", min: 0.5, max: 3, step: 0.1, object: cursor, unit: "×" }) + choices({ key: "ink", values: ["graphite", "snow", "mint"], value: cursor.ink }) : ""}`
            : "",
          enabled
            ? ""
            : range({
                key: "zoomScale",
                label: "Fixed zoom",
                min: 1,
                max: 2.5,
                step: 0.05,
                object: config(),
                unit: "×",
              }),
        );
    bindings.push(
      { key: "visible", object: cursor },
      { key: "smoothed", object: cursor },
      { key: "emphasizesClicks", object: cursor },
      { key: "smartCamera", object: extras },
    );
  }
  if (active === "audio")
    markup = sections(
      ...["microphone", "systemAudio"].map((key) =>
        take[key + "Path"]
          ? `<h3>${key === "microphone" ? "Microphone" : "System audio"}</h3>
      ${range({ key: key + "Volume", label: "Volume", max: 200, scale: 100, object: extras, unit: "%" })}
      <button data-mute="${key}">${extras[key + "Volume"] ? "Mute" : "Unmute"}</button>`
          : "",
      ),
      playback?.hasAudio ? '<div id="audioRegions" class="column"></div>' : "",
      voicePanel(),
      musicPanel() +
        (extras.music && (take.microphonePath || take.systemAudioPath)
          ? toggle({ id: "ducksMusic", label: "Lower music while you talk", on: voiceOptions().ducksMusic }) +
            "<small>Music fades under speech in your export.</small>"
          : ""),
    );
  if (active === "privacy") markup = privacyInspector();
  if (active === "cleanup") markup = cleanupPanel();
  if (active === "text") markup = titleControls();
  if (active === "captions") {
    markup = sections(...captionControls({ sw }), `<h3>Transcript</h3><div id="words" class="column"></div>`);
  }
  target.innerHTML =
    (isCapture ? layerList() : "") +
    (textTabs
      ? segment({
          key: "text-pane",
          values: [
            { id: "text", label: "Text" },
            { id: "captions", label: "Captions" },
          ],
          value: active,
        })
      : layoutTabs
        ? segment({
            key: "layout-pane",
            values: [
              { id: "layout", label: "Layout" },
              { id: "color", label: "Color" },
            ],
            value: active,
          })
        : active === "cleanup"
          ? ""
          : `<h2>${names[active]}</h2>`) +
    markup;
  all("[data-layout-pane]").forEach(
    (button) =>
      (button.onclick = () => {
        restoreColor();
        layoutPane = button.dataset.layoutPane;
        target.scrollTop = 0;
        inspector();
      }),
  );
  all("[data-text-pane]").forEach((button) => {
    button.onclick = () => openTextPane(button.dataset.textPane);
  });
  if (active === "color") bindColor();
  bindChoices();
  bindTransition();
  bindArrangement();
  bindAngles();
  if ($("audioRegions")) renderAudioRegions();
  if ($("cleanVoice")) {
    synchronizeVoice();
    bindVoice();
  }
  if ($("ducksMusic"))
    click({
      id: "ducksMusic",
      run: () => {
        change(() => {
          extras.voiceCleanup = { ...voiceOptions(), ducksMusic: !voiceOptions().ducksMusic };
        });
        inspector();
      },
    });
  if ($("words")) showTranscript($("words"));
  if (active === "text" && textTabs) bindTitles();
  if ($("pauseMessage"))
    $("pauseMessage").onchange = (event) => {
      const value = event.target.value.trim() || pauseTitle;
      const target =
        edit.extras.segments.filter((section) => section.time <= position).at(-1)?.layout || edit.extras;
      if (page() === "capture") {
        prefs.pauseMessage = value;
        storePrefs();
      }
      change(() => (target.pauseMessage = value));
      event.target.value = value;
    };
  for (const { key, id, object, scale, scoped, point } of controls) {
    if ($(id))
      $(id).onchange = (e) =>
        change(() => {
          const value = Number(e.target.value) / scale;
          if (point) applyLayerEdit({ [point]: { ...(currentScene()[point] || object), [key]: value } });
          else if (scoped) applyLayerEdit({ [key]: value });
          else object[key] = value;
        });
  }
  for (const { key, object, on, scoped } of bindings) {
    if ($(key))
      $(key).onclick = () => {
        change(() => {
          if (scoped) applyLayerEdit({ [key]: !on });
          else object[key] = !(on ?? object[key]);
        });
        inspector();
      };
  }
  for (const source of frameKeys) {
    if ($("crop" + source)) click({ id: "crop" + source, run: () => beginSourceCrop(source) });
    if ($("raise" + source))
      click({
        id: "raise" + source,
        run: () => {
          const dest =
            edit.extras.segments.filter((part) => part.time <= position).at(-1)?.layout || edit.scene;
          const order = currentScene().layerOrder;
          change(() => (dest.layerOrder = [...order.filter((key) => key !== source), source]));
          inspector();
        },
      });
    if ($("frame" + source))
      click({
        id: "frame" + source,
        run: async () => {
          if (playing) await togglePlay();
          if (isCapture && !enabledPreview()) $("live").click();
          const node = document.querySelector(`[data-place="${source}"]`);
          selectPlacement(node);
          node.focus({ preventScroll: true });
        },
      });
    const reset = $("resetCrop" + source);
    if (reset)
      reset.onclick = () => {
        change(() => {
          applyLayerEdit({
            [source + "CropAmount"]: { x: 0, y: 0 },
            [source + "CropPosition"]: { x: 0, y: 0 },
            [source + "Opacity"]: 1,
          });
        });
        inspector();
      };
  }
  if ($("circle"))
    $("circle").onclick = () => {
      change(() =>
        applyLayerEdit({ cameraShape: currentScene().cameraShape === "circle" ? "rectangle" : "circle" }),
      );
      inspector();
    };
  for (const key of ["screen", "camera"])
    all("[data-mode-" + key + "]").forEach(
      (button) =>
        (button.onclick = () => {
          change(() => applyLayerEdit({ [key + "ContentMode"]: button.getAttribute("data-mode-" + key) }));
          inspector();
        }),
    );
  all("[data-layer]").forEach(
    (button) =>
      (button.onclick = () => {
        restoreColor();
        layer = button.dataset.layer;
        inspector();
      }),
  );
  bindBackgrounds();
  all("[data-mute]").forEach(
    (button) =>
      (button.onclick = () => {
        change(() => toggleSound(button.dataset.mute));
        inspector();
      }),
  );
  if ($("addMusic")) click({ id: "addMusic", run: addMusic });
  if ($("musicVolume"))
    $("musicVolume").onchange = ({ target }) =>
      updateMusic({ ...extras.music, volume: Number(target.value) / 100, muted: false });
  if ($("muteMusic"))
    $("muteMusic").onclick = () => updateMusic({ ...extras.music, muted: !extras.music.muted });
  if ($("removeMusic")) $("removeMusic").onclick = () => updateMusic(null);
  if ($("browserShield")) {
    for (const id of ["browserShield", "bookmarks"]) {
      if ($(id))
        $(id).onclick = () => {
          const key = id === "bookmarks" ? "bookmarks" : "enabled";
          change(() => {
            extras.browserPrivacy ??= {
              options: { enabled: false, bookmarks: false, extraHeight: 0 },
              samples: [],
            };
            const options = extras.browserPrivacy.options;
            options[key] = !options[key];
          });
          inspector();
        };
    }
  }
  if (active === "privacy") bindPrivacy();
  else if (selectedMask || drawStyle || privacyDrag) resetPrivacy();
  updatePlacement();
  if (active === "motion") {
    bindZoomInspector();
    const art = all(".effect .mini");
    thumbnails.get(take.directory)?.then((result) => {
      if (result) art.forEach((tile) => (tile.style.backgroundImage = `url("${result.image}")`));
    });
    if ($("screenZoom"))
      $("screenZoom").onclick = () => {
        change(() => {
          if (!zoomPoints().length && !config().autoZoom) {
            delete extras.zoomKeyframes;
            config().autoZoom = true;
            extras.zoomEnabled = true;
          } else extras.zoomEnabled = !extras.zoomEnabled;
        });
        inspector();
      };
    if ($("rebuild"))
      $("rebuild").onclick = () => {
        change(() => {
          selectedZoomPoint = -1;
          delete extras.zoomKeyframes;
          extras.manualZoom = [];
          config().autoZoom = true;
          extras.zoomEnabled = true;
        });
        inspector();
      };
    for (const key of ["strength", "ink", "effect"]) {
      all("[data-" + key + "]").forEach(
        (button) =>
          (button.onclick = () => {
            change(() => {
              if (key === "strength") {
                extras.strength = button.dataset.strength;
                extras.manualZoom.forEach((event) => (event.targetScale = magnification()));
                const points = extras.zoomKeyframes || [];
                const max = points.reduce((value, point) => Math.max(value, point.amount), 0);
                if (max)
                  for (const key of points) key.amount = (key.amount / max) * (1 - 1 / magnification());
              } else extras.cursor[key] = button.dataset[key];
            });
            inspector();
          }),
      );
    }
  }
  if ($("addZoom"))
    $("addZoom").onclick = () => {
      const t = Math.min(position, Math.max(0, duration - 0.3));
      const points = zoomPoints();
      const last = points.filter((point) => point.time <= t).at(-1);
      const next = points.find((point) => point.time > t);
      const length = Math.min(duration - t, 3, next ? next.time - t : 3);
      if (length < 0.1 || (last && last.amount > 0) || (next && next.amount > 0))
        return notify("Choose an empty part of the zoom track or add a zoom point here.");
      change(() => {
        extras.zoomEnabled = true;
        const event = {
          startTime: t,
          peakStart: t + length * 0.18,
          peakEnd: t + length * 0.8,
          endTime: t + length,
          centerX: 0.5,
          centerY: 0.5,
          targetScale: magnification(),
        };
        selectedZoomPoint = -1;
        if (!extras.zoomKeyframes) extras.manualZoom.push(event);
        else {
          const added = eventPoints(event).filter(
            (point) => !points.some((existing) => Math.abs(existing.time - point.time) < 0.001),
          );
          replaceZoomPoints([...points, ...added].sort((a, b) => a.time - b.time));
        }
      });
      inspector();
    };
  for (const [action, array] of Object.entries({
    removezoom: extras.manualZoom,
    restore: edit.cuts,
  })) {
    all("[data-" + action + "]").forEach(
      (button) =>
        (button.onclick = () => {
          change(() => array.splice(Number(button.dataset[action]), 1));
          inspector();
        }),
    );
  }
  if ($("addCaption")) bindCaptions();
  if (active === "cleanup") bindCleanup();
}
const speechLanguages = Object.entries({
  auto: "Automatic",
  ar: "Arabic",
  bg: "Bulgarian",
  ca: "Catalan",
  zh: "Chinese",
  hr: "Croatian",
  cs: "Czech",
  da: "Danish",
  nl: "Dutch",
  en: "English",
  et: "Estonian",
  fi: "Finnish",
  fr: "French",
  de: "German",
  el: "Greek",
  he: "Hebrew",
  hi: "Hindi",
  hu: "Hungarian",
  id: "Indonesian",
  it: "Italian",
  ja: "Japanese",
  ko: "Korean",
  lv: "Latvian",
  lt: "Lithuanian",
  ms: "Malay",
  no: "Norwegian",
  fa: "Persian",
  pl: "Polish",
  pt: "Portuguese",
  ro: "Romanian",
  ru: "Russian",
  sk: "Slovak",
  sl: "Slovenian",
  es: "Spanish",
  sv: "Swedish",
  ta: "Tamil",
  th: "Thai",
  tr: "Turkish",
  uk: "Ukrainian",
  vi: "Vietnamese",
}).map(([id, label]) => ({ id, label }));
let speechJob = "";
async function transcribe() {
  if (speechJob) return;
  const token = opening;
  const directory = take.directory;
  const current = () =>
    take &&
    playback &&
    edit &&
    pathKey(take.directory) === pathKey(directory) &&
    ["editor", "library"].includes(page());
  speechJob = directory;
  const button = $("transcribe");
  button.disabled = true;
  button.textContent = "Transcribing…";
  try {
    await saved;
    if (token !== opening || !current()) return;
    const result = await native({
      cmd: "transcribeTake",
      directory,
      language: prefs.speechLanguage || "auto",
      audioSource: prefs.speechSource || "auto",
    });
    if (!current()) {
      notify("Transcript saved");
      return;
    }
    transcript = result.transcript;
    mistakes = result.mistakes;
    if (!edit.captions.cues.length && token === opening) {
      change(() => (edit.captions.cues = result.cues));
      await saved;
    }
    notify("Transcript ready");
  } finally {
    speechJob = "";
    if (take && edit && playback) {
      if (page() === "editor") {
        inspector();
        timeline();
      } else if (page() === "library") libraryDetail();
    }
  }
}
function showTranscript(target) {
  const words = transcript?.words || [];
  target.innerHTML = `<div class="words">${
    words.length
      ? words
          .map(
            (word, i) =>
              `<button data-word="${i}" class="${edit.cuts.some((c) => c.isEnabled !== false && word.startTime >= c.start && word.startTime < c.end) ? "cut" : ""}">${esc(word.text)}</button>`,
          )
          .join(" ")
      : esc(transcript?.text || "No transcript yet.")
  }</div>
  <div class="row"><button id="transcribe" ${!speechJob && (take.microphonePath || take.systemAudioPath) ? "" : "disabled"}>${speechJob === take.directory ? "Transcribing…" : (transcript ? "Regenerate" : "Generate") + " transcript"}</button></div>`;
  const container = target.querySelector(".words");
  container.onclick = (event) => {
    const button = event.target.closest("[data-word]");
    if (!button) return;
    const index = Number(button.dataset.word);
    const item = speechStrip?.items.find((entry) => entry.kind === "word" && entry.index === index);
    if (page() === "editor" && item && railTime.output(item.start) < railTime.output(item.end))
      selectSpoken({ event, target: item });
    else seek(words[index].startTime).catch(failure);
  };
  if (page() === "editor") refreshSpokenSelection();
  updateSpokenWord();
  click({ id: "transcribe", run: transcribe });
}
