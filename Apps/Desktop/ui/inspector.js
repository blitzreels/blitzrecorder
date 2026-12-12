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
const backgrounds = ["black", "obsidian", "darkSlate", "midnight", "emeraldMesh"];
const tones = ["#000", "#282831", "#49556b", "#235390", "#19a78d"];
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
  const data = copy(payload());
  const token = opening;
  saved = saved
    .catch(() => {})
    .then(async () => {
      const result = await native({ cmd: "saveEdit", ...data });
      if (token === opening) {
        map = result;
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
  $("toolbar").innerHTML = `${tool({ id: "library", glyph: "back", label: "Back to Recordings" })}
    <span class="title ellipsis">${esc(take.title)}</span>${formatOptions()}
    <button id="focus" class="bare ${focusMode ? "on" : ""}" title="Focus" aria-label="Focus">${icon("focus")}<span class="compact">Focus</span></button>
    ${tool({ id: "undo", glyph: "undo", label: "Undo" })}${tool({ id: "redo", glyph: "redo", label: "Redo" })}
    <button id="ai" title="Ask AI about this recording">${icon("ai")}AI${icon("down")}</button>
    <button id="share" class="big" title="Share a watch link">${icon("link")}Share</button>
    <button id="export" class="accent big">${icon("export")}Export</button>`;
  click({ id: "library", run: showLibrary });
  click({ id: "undo", run: () => undo() });
  click({ id: "redo", run: () => undo(true) });
  click({
    id: "focus",
    run: () => {
      focusMode = !focusMode;
      $("nav").hidden = focusMode;
      $("inspector").hidden = focusMode;
      $("tools").hidden = focusMode;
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
        tab = button.dataset.tab;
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
    background: ["Black", "Obsidian", "Dark slate", "Midnight", "Emerald mesh"][
      backgrounds.indexOf(edit.scene.backgroundStyle)
    ],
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
    return `<h3>${names[key]}</h3>${choices({ key: "mode-" + key, values: ["fit", "fill"], value: scene[mode] })}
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
  const bg = `<div class="line"><h3>Background</h3><small>${["Black", "Obsidian", "Dark slate", "Midnight", "Emerald mesh"][backgrounds.indexOf(scene.backgroundStyle)]}</small></div>
    <div class="swatches">${backgrounds
      .map(
        (key, i) => `<button data-bg="${key}" title="${key}" aria-label="${key}"
    class="${scene.backgroundStyle === key ? "active" : ""}" style="background:radial-gradient(at 20% 0,${tones[i]},${i ? "#09090c" : "black"})"></button>`,
      )
      .join("")}</div>
    ${range({ key: "canvasPadding", label: "Padding", max: 25, scale: 100, unit: "%" })}`;
  const color = () =>
    !has("camera")
      ? ""
      : `<div class="line"><h3>Camera color</h3><button class="quiet" id="resetColor">Reset</button></div>
    ${["Exposure", "Contrast", "Saturation", "Warmth"]
      .map((label) => range({ key: "cam" + label, label, min: -1, max: 1, step: 0.05, object: config() }))
      .join("")}`;
  const grid = `<h3>${isCapture ? "Arrangement" : "Scene layout"}</h3><div class="layouts">${sceneChoices(false)}</div>`;
  let markup;
  if (active === "layout")
    markup = isCapture
      ? sections(grid)
      : sections(grid, bg, sourceBlock("screen"), sourceBlock("camera"), color());
  if (active === "background") markup = sections(bg);
  if (active === "camera" || active === "screen") markup = sections(sourceBlock(active));
  if (active === "color") markup = sections(color());
  if (active === "motion") {
    const cursor = extras.cursor;
    const count = extras.manualZoom.length + (config().autoZoom ? clicks.length : 0);
    const enabled = extras.zoomEnabled && count > 0;
    function effect({ id, label, detail, on }) {
      return `<div class="effect row"><span class="mini ${id}"><i></i></span>
        <div class="grow"><strong>${label}</strong><small>${detail}</small></div>
        <button id="${id}" aria-label="${label}" class="switch ${on ? "on" : ""}" role="switch" aria-checked="${on}"></button></div>`;
    }
    const detail = count
      ? count + " zoom" + (count === 1 ? "" : "s") + ". Eases back after each one."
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
          `<h3>Zoom</h3>
      ${count || clicks.length ? effect({ id: "screenZoom", label: "Screen zoom", detail, on: enabled }) : "<p>" + detail + "</p>"}
      <div class="column"><small>Strength</small>${choices({ key: "strength", values: ["subtle", "medium", "strong"], value: extras.strength })}</div>
      <div class="motionActions row"><button id="addZoom">${icon("zoom")}Add zoom at playhead</button>
      ${clicks.length ? '<button id="rebuild" class="quiet">Rebuild from clicks</button>' : ""}</div>
      ${has("camera") && (count || clicks.length) ? effect({ id: "smartCamera", label: "Smart camera", detail: "Move the inset away from zoom targets.", on: extras.smartCamera }) : ""}
      ${extras.manualZoom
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
      ${playback.hasPointer ? effect({ id: "smoothed", label: "Smooth movement", detail: "Soften small changes in direction.", on: cursor.smoothed }) : ""}
      ${playback.hasClicks ? effect({ id: "emphasizesClicks", label: "Emphasize clicks", detail: hints[cursor.effect], on: cursor.emphasizesClicks }) + choices({ key: "effect", values: ["ring", "ripple", "halo"], value: cursor.effect }) : ""}
      ${playback.hasPointer ? range({ key: "cursorScale", label: "Cursor size", min: 0.5, max: 3, step: 0.1, object: cursor, unit: "×" }) + choices({ key: "ink", values: ["graphite", "snow", "mint"], value: cursor.ink }) : ""}`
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
      { key: "smoothed", object: cursor },
      { key: "emphasizesClicks", object: cursor },
      { key: "smartCamera", object: extras },
    );
  }
  if (active === "audio")
    markup =
      sections(
        ...["microphone", "systemAudio"].map((key) =>
          take[key + "Path"]
            ? `<h3>${key === "microphone" ? "Microphone" : "System audio"}</h3>
      ${range({ key: key + "Volume", label: "Volume", max: 200, scale: 100, object: extras, unit: "%" })}
      <button data-mute="${key}">${extras[key + "Volume"] ? "Mute" : "Unmute"}</button>`
            : "",
        ),
      ) || "<p>No audio tracks in this recording.</p>";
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
  if (active === "cleanup")
    markup = sections(
      `<h3>Silence</h3>${slider({ id: "threshold", label: "Threshold", min: -70, max: -15, value: -40, unit: " dB" })}
      ${slider({ id: "minimum", label: "Minimum pause", min: 0.2, max: 3, step: 0.1, value: 0.6, unit: " s" })}
      <button id="silence" ${playback.peaks.length ? "" : "disabled"}>Cut silence</button>`,
      `<h3>Mistakes</h3>${
        mistakes.length
          ? `<button id="mistakes">Cut ${mistakes.length} mistakes</button>`
          : "<p>" +
            (transcript
              ? "No repeated lines or filler words found."
              : "Generate a transcript to find mistakes.") +
            "</p>"
      }`,
      `<h3>Removed ranges</h3>${
        edit.cuts.length
          ? edit.cuts
              .map(
                (cut, i) => `<div class="line"><span>${precise(cut.start)} – ${precise(cut.end)}</span>
      <button data-restore="${i}">Restore</button></div>`,
              )
              .join("")
          : "<p>No cuts.</p>"
      }`,
    );
  if (active === "text") {
    const cap = edit.captions;
    markup = sections(
      `<h3>Transcript</h3><div id="words" class="column"></div>`,
      cap.cues.length
        ? `${sw({ key: "isEnabled", label: "Captions", object: cap })}${choices({ key: "style", values: ["outline", "background"], value: cap.style })}
      ${choices({ key: "size", values: ["small", "medium", "large"], value: cap.size })}
      ${choices({ key: "position", values: ["bottom", "top"], value: cap.position })}
      <button id="srt">Export subtitles (.srt)</button>
      ${cap.cues
        .map(
          (cue, i) => `<label class="column"><small>${precise(cue.start)}</small><input data-cue="${i}"
        value="${esc(cue.text)}" aria-label="Caption ${i + 1}"></label>`,
        )
        .join("")}`
        : "",
    );
  }
  target.innerHTML = (isCapture ? layerList() : "") + `<h2>${names[active]}</h2>` + markup;
  bindChoices();
  if ($("words")) showTranscript($("words"));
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
  all("[data-bg]").forEach(
    (button) =>
      (button.onclick = () => {
        change(() => (scene.backgroundStyle = button.dataset.bg));
        inspector();
      }),
  );
  all("[data-mute]").forEach(
    (button) =>
      (button.onclick = () => {
        const key = button.dataset.mute + "Volume";
        change(() => (extras[key] = extras[key] ? 0 : 1));
        inspector();
      }),
  );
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
    const art = all(".effect .mini");
    thumbnails.get(take.directory)?.then((result) => {
      if (result) art.forEach((tile) => (tile.style.backgroundImage = `url("${result.image}")`));
    });
    if ($("screenZoom"))
      $("screenZoom").onclick = () => {
        change(() => {
          if (!edit.extras.manualZoom.length && !config().autoZoom) {
            config().autoZoom = true;
            extras.zoomEnabled = true;
          } else extras.zoomEnabled = !extras.zoomEnabled;
        });
        inspector();
      };
    if ($("rebuild"))
      $("rebuild").onclick = () => {
        change(() => {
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
              } else extras.cursor[key] = button.dataset[key];
            });
            inspector();
          }),
      );
    }
  }
  if ($("addZoom"))
    $("addZoom").onclick = () => {
      const t = Math.min(position, Math.max(0, duration - 0.3)),
        length = Math.min(duration - t, 3);
      change(() => {
        extras.zoomEnabled = true;
        extras.manualZoom.push({
          startTime: t,
          peakStart: t + length * 0.18,
          peakEnd: t + length * 0.8,
          endTime: t + length,
          centerX: 0.5,
          centerY: 0.5,
          targetScale: magnification(),
        });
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
  for (const key of ["style", "size", "position"])
    all("[data-" + key + "]").forEach(
      (button) =>
        (button.onclick = () => {
          change(() => (edit.captions[key] = button.dataset[key]));
          inspector();
        }),
    );
  all("[data-cue]").forEach(
    (input) =>
      (input.onchange = () =>
        change(() => {
          const cue = edit.captions.cues[Number(input.dataset.cue)];
          cue.text = input.value;
          cue.words = [];
        })),
  );
  if ($("srt"))
    click({
      id: "srt",
      run: async () => {
        await engine({
          command: "exportSrt",
          ...project(),
          duration,
          captions: edit.captions,
          cuts: edit.cuts,
        });
        await reveal();
      },
    });
  if ($("silence"))
    click({
      id: "silence",
      run: async () => {
        await saved;
        const result = await native({
          cmd: "detectSilence",
          ...project(),
          thresholdDb: Number($("threshold").value),
          minimumDuration: Number($("minimum").value),
        });
        change(() => (edit.cuts = result.cuts));
        inspector();
        notify(result.silenceCount + " pauses found");
      },
    });
  if ($("mistakes"))
    click({
      id: "mistakes",
      run: async () => {
        await saved;
        const result = await engine({ command: "applyMistakeCuts", ...project() });
        change(() => (edit.cuts = result.cuts));
        inspector();
      },
    });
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
  <div class="row"><button id="transcribe" ${playback.peaks.length ? "" : "disabled"}>${transcript ? "Regenerate" : "Generate"} transcript</button></div>`;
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
  click({
    id: "transcribe",
    run: async () => {
      const button = $("transcribe");
      button.disabled = true;
      button.textContent = "Transcribing…";
      try {
        await saved;
        const result = await native({ cmd: "transcribeTake", ...project() });
        transcript = result.transcript;
        mistakes = result.mistakes;
        change(() => (edit.captions = result.captions));
      } finally {
        if (page() === "editor") inspector();
        else libraryDetail();
      }
    },
  });
}
async function exportSheet() {
  if (playing) await togglePlay();
  const recipe = config();
  modal(`<div class="stack"><h1>Export video</h1><p>${esc(take.title)} · ${precise(map.editedDuration)}</p>
    <div class="group"><div class="line"><span>Format</span><strong>MP4 · H.264</strong></div>
    <p>${sourceInfo()}</p></div><div class="field"><label for="height">Resolution</label>
    ${picker({
      id: "height",
      label: "Resolution",
      value: recipe.exportHeight,
      values: [0, 720, 1080, 2160].map((id) => ({
        id,
        label: id ? id + "p" : "Canvas · " + edit.scene.canvasWidth + " × " + edit.scene.canvasHeight,
      })),
    })}</div>
    <div class="field"><span>Export FPS</span>${segment({
      key: "rate",
      value: recipe.exportFps,
      values: [24, 30, 60].map((id) => ({ id, label: id + " fps" })),
    })}</div>
    <p>Each export saves a new file in the recording folder.</p></div>
    <div class="actions"><button data-close>Close</button><button id="saveVideo" class="accent big">${icon("export")}Export video</button></div>`);
  $("height").onchange = (e) => change(() => (recipe.exportHeight = Number(e.target.value)));
  all("[data-rate]").forEach(
    (button) =>
      (button.onclick = () => {
        change(() => (recipe.exportFps = Number(button.dataset.rate)));
        exportSheet();
      }),
  );
  click({ id: "saveVideo", run: exportVideo });
}
async function exportVideo() {
  busy = true;
  modal(
    '<div class="stack"><div class="line"><h2>Exporting video…</h2><strong id="percent">0%</strong></div><progress id="progress" max="1"></progress></div>',
  );
  $("sheet").oncancel = (e) => e.preventDefault();
  try {
    await saved;
    const result = await native({ cmd: "exportTake", ...payload() });
    modal(`<div class="stack"><h2>Video exported</h2><p>${esc(result.outputPath)}</p></div>
      <div class="actions"><button data-close>Done</button><button id="shareExport">${icon("link")}Share</button><button class="accent" id="revealExport">Show in folder</button></div>`);
    click({ id: "shareExport", run: () => shareSheet({ file: result.outputPath }) });
    click({ id: "revealExport", run: reveal });
    return result;
  } catch (error) {
    modal(`<div class="stack"><h2>Export failed</h2><p>${esc(error.message)}</p></div>
      <div class="actions"><button data-close>Close</button><button id="retry">Retry</button></div>`);
    click({ id: "retry", run: exportSheet });
  } finally {
    busy = false;
    $("sheet").oncancel = null;
  }
}
