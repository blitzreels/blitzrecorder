"use strict";

const names = {
  layout: "Layout",
  screen: "Screen",
  camera: "Camera",
  color: "Color",
  background: "Background",
  motion: "Motion",
  text: "Text",
  cleanup: "Cleanup",
  audio: "Audio",
  privacy: "Privacy",
};
const tools = ["layout", "motion", "text", "cleanup", "audio", "privacy"];
function currentBackground() {
  const { aliases, presets } = init.backgrounds;
  const current = currentScene();
  const fallback = aliases[current.backgroundStyle] ?? current.backgroundStyle;
  const value = (current.backdrop ?? edit.extras.backdrop ?? fallback).split("|")[0];
  const preset = presets.find((item) => item.id === (aliases[value] ?? value));
  if (preset) return preset;
  if (/^color:[0-9a-f]{6}$/i.test(value))
    return { id: value, label: "Custom color", color: "#" + value.slice(6) };
  return { id: "", label: "Mac background" };
}
function chooseBackground(id) {
  change(() => {
    const dest = edit.extras.segments.filter((section) => section.time <= position).at(-1)?.layout;
    (dest || edit.extras).backdrop = id;
    const portable = Object.entries(init.backgrounds.aliases).find(([, target]) => target === id)?.[0];
    (dest || edit.scene).backgroundStyle = portable || (id === "black" ? "black" : "midnight");
  });
  inspector();
}
function backgroundPalette() {
  const current = currentBackground();
  const { presets } = init.backgrounds;
  const expanded = $("moreBackgrounds")?.open || presets.slice(10).some((item) => item.id === current.id);
  const swatches = (items) =>
    `<div class="swatches">${items
      .map(
        ({ id, file, label }) =>
          `<button data-bg="${id}" title="${esc(label)}" aria-label="${esc(label)}" aria-pressed="${id === current.id}"
      class="${id === current.id ? "active" : ""}" style="background-image:url('gradients/${file}-0.jpg')"></button>`,
      )
      .join("")}</div>`;
  return `<div class="line"><h3>Background</h3><small>${esc(current.label)}</small></div>
    ${swatches(presets.slice(0, 10))}
    <details id="moreBackgrounds" ${expanded ? "open" : ""}><summary>More backgrounds</summary>${swatches(presets.slice(10))}</details>
    <label class="line" for="customColor">Custom color<input type="color" id="customColor" value="${current.color || "#212126"}"></label>`;
}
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
  const token = opening;
  saved = saved
    .catch(() => {})
    .then(async () => {
      const result = await native({ cmd: "saveEdit", ...data });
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
  if (page() === "capture") {
    apply();
    preview();
    return;
  }
  historyBack.push(copy(edit));
  if (historyBack.length > 80) historyBack.shift();
  historyForward.length = 0;
  apply();
  fitStage();
  updatePosition();
  save();
}
function undo(redo = false) {
  const from = redo ? historyForward : historyBack;
  if (!from.length) return;
  (redo ? historyBack : historyForward).push(copy(edit));
  edit = from.pop();
  editor();
  save();
}
function editor() {
  $("toolbar").innerHTML = `
    <span class="title ellipsis">${esc(take.title)}</span>${formatOptions()}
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
        tab = button.dataset.tab;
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
  const target = $("inspector");
  const isCapture = page() === "capture";
  const active = isCapture ? layer : tab;
  const scene = edit.scene,
    current = currentScene(),
    extras = edit.extras;
  const controls = [];
  const bindings = [];
  function range({ key, id = key, label, min, max, step = 1, unit = "", scale = 1, object = scene }) {
    controls.push({ key, id, object, scale });
    return slider({ id, label, min, max, step, unit, value: object[key] * scale });
  }
  function sw({ key, label, object = scene }) {
    bindings.push({ key, object });
    return toggle({ id: key, label, on: object[key] });
  }
  function sourceBlock(key) {
    if (!has(key)) return "";
    const mode = key + "ContentMode";
    const canRaise =
      has("camera") &&
      has("screen") &&
      current.cameraEnabled &&
      current.screenEnabled &&
      current.layerOrder.at(-1) !== key;
    return `<div class="line"><h3>${names[key]}</h3><div class="row">
      ${canRaise ? `<button class="quiet" id="raise${key}">Bring to front</button>` : ""}
      <button class="quiet" id="frame${key}" ${current[key + "Enabled"] && !activePause() ? "" : "disabled"}>Adjust frame</button>
    </div></div>${choices({ key: "mode-" + key, values: ["fit", "fill"], value: scene[mode] })}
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
              object: scene[amount],
              unit: "%",
            }) +
            range({
              id: offset + axis,
              key: axis,
              label: "Position " + axisName,
              min: -100,
              max: 100,
              scale: 100,
              object: scene[offset],
              unit: "%",
            })
          );
        })
        .join("")}
      ${range({ key: key + "Opacity", label: "Opacity", min: 1, max: 100, scale: 100, unit: "%" })}
      <button id="resetCrop${key}" class="quiet">Reset crop &amp; opacity</button></details>
      ${key === "camera" ? toggle({ id: "circle", label: "Circle camera", on: current.cameraShape === "circle" }) : ""}`;
  }
  const bg = `${backgroundPalette()}
    ${range({ key: "canvasPadding", label: "Padding", max: 25, scale: 100, unit: "%" })}`;
  const color = () =>
    !has("camera")
      ? ""
      : `<div class="line"><h3>Camera color</h3><button class="quiet" id="resetColor">Reset</button></div>
    ${["Exposure", "Contrast", "Saturation", "Warmth"]
      .map((label) => range({ key: "cam" + label, label, min: -1, max: 1, step: 0.05, object: config() }))
      .join("")}`;
  const grid = `<h3>${isCapture ? "Arrangement" : "Scene layout"}</h3><div class="layouts">${sceneChoices(false)}</div>${anglePicker()}${activePause() ? `<label class="column">Message<input id="pauseMessage" maxlength="160" value="${esc(activePause())}"></label><small>Audio and original video tracks keep recording.</small>` : ""}`;
  let markup;
  if (active === "layout")
    markup = isCapture
      ? sections(grid)
      : sections(grid, transitionSection(), bg, sourceBlock("screen"), sourceBlock("camera"), color());
  if (active === "background") markup = sections(bg);
  if (active === "camera" || active === "screen")
    markup = sections((active === "camera" ? anglePicker() : "") + sourceBlock(active));
  if (active === "color") markup = sections(color());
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
  if (active === "privacy") {
    const sources = [
      ...["screen", "camera"].filter(has).map((id) => ({ id, label: names[id] })),
      ...(metadata.isMacProject ? [] : [{ id: "canvas", label: "Entire canvas" }]),
    ];
    markup = sections(
      `<h3>Hide part of the video</h3>
      <p>Choose a layer to follow its crop and zoom. Mark a range with I and O to limit the mask in time.</p>
      <button id="addMask">${icon("plus")}Add privacy mask</button>`,
      has("screen")
        ? `${toggle({ id: "browserShield", label: "Blur browser toolbar", on: extras.browserPrivacy?.options.enabled })}
      ${extras.browserPrivacy?.options.enabled ? toggle({ id: "bookmarks", label: "Include bookmarks", on: extras.browserPrivacy.options.bookmarks }) : ""}`
        : "",
      ...extras.masks.map((mask, index) => {
        const from = mask.start ?? 0,
          to = mask.end || duration;
        return `<div class="line"><h3>Mask ${index + 1}</h3>
          <button data-removemask="${index}" class="quiet">Remove</button></div>
          <div class="line">
          ${picker({ id: "maskSource" + index, label: "Layer", values: sources, value: mask.source || "canvas" })}
          ${picker({
            id: "maskStyle" + index,
            label: "Style",
            values: [
              { id: "cover", label: "Black box" },
              { id: "blur", label: "Blur" },
            ],
            value: mask.style || "cover",
          })}
          </div>
          ${["x", "y", "width", "height"]
            .map((key) =>
              range({
                key,
                object: mask,
                id: "mask" + index + key,
                label: { x: "Left", y: "Top", width: "Width", height: "Height" }[key],
                min: key.length === 1 ? 0 : 1,
                max: key.length === 1 ? 99 : 100,
                scale: 100,
                unit: "%",
              }),
            )
            .join("")}
          <div class="timing">
          <label>From (s)<input type="number" step="0.01" value="${Number(from.toFixed(3))}" min="0" max="${to}" id="maskStart${index}"></label>
          <label>To (s)<input type="number" step="0.01" value="${Number(to.toFixed(3))}" min="${from}" max="${duration}" id="maskEnd${index}"></label>
          </div>
          <div class="line"><button class="quiet" id="showMask${index}">Show mask</button>
          <button class="quiet" id="rangeMask${index}">Use selection</button></div>`;
      }),
    );
  }
  if (active === "cleanup") markup = cleanupPanel();
  if (active === "text") {
    markup = sections(
      titleControls(),
      ...captionControls({ sw }),
      `<h3>Transcript</h3><div id="words" class="column"></div>`,
    );
  }
  target.innerHTML =
    (isCapture ? layerList() : "") + (active === "cleanup" ? "" : `<h2>${names[active]}</h2>`) + markup;
  bindChoices();
  bindTransition();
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
  if ($("addTitle")) bindTitles();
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
  for (const { key, id, object, scale } of controls) {
    if ($(id)) $(id).onchange = (e) => change(() => (object[key] = Number(e.target.value) / scale));
  }
  for (const { key, object } of bindings) {
    if ($(key))
      $(key).onclick = () => {
        change(() => (object[key] = !object[key]));
        inspector();
      };
  }
  for (const source of ["screen", "camera"]) {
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
          for (const field of ["CropAmount", "CropPosition"]) scene[source + field] = { x: 0, y: 0 };
          scene[source + "Opacity"] = 1;
        });
        inspector();
      };
  }
  if ($("circle"))
    $("circle").onclick = () => {
      const dest = edit.extras.segments.filter((section) => section.time <= position).at(-1)?.layout || scene;
      change(() => (dest.cameraShape = dest.cameraShape === "circle" ? "rectangle" : "circle"));
      inspector();
    };
  if ($("resetColor"))
    $("resetColor").onclick = () => {
      change(() =>
        Object.keys(config())
          .filter((key) => key.startsWith("cam"))
          .forEach((key) => (config()[key] = 0)),
      );
      inspector();
    };
  for (const key of ["screen", "camera"])
    all("[data-mode-" + key + "]").forEach(
      (button) =>
        (button.onclick = () => {
          change(() => (scene[key + "ContentMode"] = button.getAttribute("data-mode-" + key)));
          inspector();
        }),
    );
  all("[data-layer]").forEach(
    (button) =>
      (button.onclick = () => {
        layer = button.dataset.layer;
        inspector();
      }),
  );
  all("[data-bg]").forEach((button) => (button.onclick = () => chooseBackground(button.dataset.bg)));
  if ($("customColor"))
    $("customColor").onchange = ({ target }) =>
      chooseBackground("color:" + target.value.slice(1).toUpperCase());
  all("[data-mute]").forEach(
    (button) =>
      (button.onclick = () => {
        const key = button.dataset.mute + "Volume";
        change(() => (extras[key] = extras[key] ? 0 : 1));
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
  if ($("addMask")) {
    function maskRange() {
      if (markIn == null || markOut == null || Math.abs(markOut - markIn) < 0.035) return null;
      return { start: Math.min(markIn, markOut), end: Math.max(markIn, markOut) };
    }
    $("addMask").onclick = () => {
      const area = maskRange() || { start: 0, end: duration };
      const source = current.screenEnabled && has("screen") ? "screen" : has("camera") ? "camera" : "canvas";
      change(() =>
        extras.masks.push({
          id: crypto.randomUUID(),
          source,
          style: "cover",
          ...area,
          x: 0.25,
          y: 0.4,
          width: 0.5,
          height: 0.2,
        }),
      );
      inspector();
      $("maskSource" + (extras.masks.length - 1)).scrollIntoView({ block: "nearest" });
    };
    extras.masks.forEach((mask, i) => {
      for (const field of ["Source", "Style"]) {
        $("mask" + field + i).onchange = (e) => change(() => (mask[field.toLowerCase()] = e.target.value));
      }
      for (const field of ["Start", "End"]) {
        $("mask" + field + i).onchange = () => {
          const start = $("maskStart" + i).valueAsNumber,
            end = $("maskEnd" + i).valueAsNumber;
          if (!(start >= 0 && end > start && end <= duration + 0.001))
            notify("Set a range inside the recording.");
          else change(() => Object.assign(mask, { start, end: Math.min(duration, end) }));
          inspector();
        };
      }
      $("rangeMask" + i).onclick = () => {
        const area = maskRange();
        if (!area) return notify("Mark the start with I and the end with O.");
        change(() => Object.assign(mask, area));
        inspector();
      };
      $("showMask" + i).onclick = () => seek(((mask.start || 0) + (mask.end || duration)) / 2);
    });
  }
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
    removemask: extras.masks,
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
              `<button data-word="${i}" class="${edit.cuts.some((c) => word.startTime >= c.start && word.startTime < c.end) ? "cut" : ""}">${esc(word.text)}</button>`,
          )
          .join(" ")
      : esc(transcript?.text || "No transcript yet.")
  }</div>
  <div class="row"><button id="transcribe" ${!speechJob && (take.microphonePath || take.systemAudioPath) ? "" : "disabled"}>${speechJob === take.directory ? "Transcribing…" : (transcript ? "Regenerate" : "Generate") + " transcript"}</button></div>`;
  let anchor = null;
  all("[data-word]").forEach(
    (button) =>
      (button.onclick = (event) => {
        const word = words[Number(button.dataset.word)];
        if (event.shiftKey && anchor && page() === "editor") {
          cutRange({
            a: Math.min(anchor.startTime, word.startTime),
            b: Math.max(anchor.endTime, word.endTime),
          });
          anchor = null;
        } else {
          anchor = word;
          seek(word.startTime);
        }
      }),
  );
  click({ id: "transcribe", run: transcribe });
}
