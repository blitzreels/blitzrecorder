"use strict";

let selectedCaption = null;
let visibleCaptions = [];
let captionLoad = 0;
async function captionTimeline(state = edit) {
  const { cues } = await engine({
    command: "desktopCaptionTimeline",
    captions: state.captions,
    cuts: state.cuts,
  });
  return cues;
}
async function refreshCaptions() {
  const token = ++captionLoad;
  const { captions } = edit;
  if (!captions.isEnabled || !captions.cues.length) {
    visibleCaptions = [];
    $("caption").hidden = true;
    updateTextCanvas();
    return;
  }
  const cues = await captionTimeline();
  if (token !== captionLoad || edit?.captions !== captions || !playback) return;
  visibleCaptions = cues;
  updateCaption();
  updateTextCanvas();
}
function captionAt(time) {
  let left = 0,
    right = visibleCaptions.length;
  while (left < right) {
    const middle = (left + right) >> 1;
    if (visibleCaptions[middle].start <= time) left = middle + 1;
    else right = middle;
  }
  const candidate = visibleCaptions[left - 1];
  return candidate && time < candidate.end ? candidate : null;
}
function captionBox({ track, width, height }) {
  const [[left, top], [w, h]] = track.frame || [
    [0.07, track.position === "top" ? 0.08 : 0.62],
    [0.86, 0.3],
  ];
  const x = Math.round(width * clamp({ value: left, max: 0.99 }));
  const y = Math.round(height * clamp({ value: top, max: 0.99 }));
  return {
    x,
    y,
    w: Math.min(width - x, Math.max(1, Math.floor(w * width))),
    h: Math.min(height - y, Math.max(1, Math.floor(h * height))),
  };
}
function drawCaption({ canvas, text, width, height, track }) {
  const { x, y, w, h } = captionBox({ track, width, height });
  canvas.width = w;
  canvas.height = h;
  if (!text) return { x, y };
  const ctx = canvas.getContext("2d");
  const side = Math.min(width, height);
  const pad = side * 0.012,
    outer = side * 0.01,
    inset = Math.min(pad + outer, Math.min(w, h) * 0.1);
  let font = side * ({ small: 0.04, medium: 0.05, large: 0.065 }[track.size] || 0.05);
  let lines;
  for (let i = 0; i < 36; i++) {
    ctx.font = `600 ${font}px Inter, sans-serif`;
    lines = wrapLines({ ctx, text, max: Math.max(1, w - 2 * inset) });
    if (lines.length * font * 1.18 + inset * 2 <= h || font < 1) break;
    font *= 0.9;
  }
  const advance = font * 1.18;
  const block = track.frame ? h : Math.min(h, Math.ceil(lines.length * advance + 2 * inset));
  const top = track.frame || track.position === "top" ? 0 : h - block;
  const center = top + block / 2;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  if (track.shadow !== false) {
    ctx.shadowColor = "rgba(0,0,0,.7)";
    ctx.shadowBlur = side * 0.004;
    ctx.shadowOffsetY = side * 0.002;
  }
  if (track.style === "background") {
    ctx.fillStyle = "rgba(0,0,0,.82)";
    ctx.beginPath();
    ctx.roundRect(outer, top + outer, w - 2 * outer, block - 2 * outer, 0.6 * pad);
    ctx.fill();
  }
  ctx.strokeStyle = "#000";
  ctx.lineWidth = Math.max(1, font * 0.05);
  ctx.lineJoin = "round";
  ctx.fillStyle = "white";
  for (const [i, line] of lines.entries()) {
    const baseline = center + (i - (lines.length - 1) / 2) * advance;
    if (track.style === "outline") {
      ctx.strokeText(line, w / 2, baseline);
      ctx.save();
      ctx.shadowColor = "transparent";
      ctx.fillText(line, w / 2, baseline);
      ctx.restore();
    } else ctx.fillText(line, w / 2, baseline);
  }
  return { x, y, top, block };
}
function updateCaption() {
  const track = captionPreview();
  const cue = track.isEnabled && captionAt(position);
  const canvas = $("caption");
  canvas.hidden = !cue;
  if (!cue) return;
  const { canvasWidth: width, canvasHeight: height } = edit.scene;
  const key = JSON.stringify([
    cue.text,
    track.size,
    track.style,
    track.position,
    track.frame,
    track.shadow,
    width,
    height,
  ]);
  if (canvas.dataset.key === key) return;
  const {
    x,
    y,
    top = 0,
    block = canvas.height,
  } = drawCaption({ canvas, track, text: cue.text, width, height });
  canvas.dataset.bounds = JSON.stringify({
    x: x / width,
    y: (y + top) / height,
    width: canvas.width / width,
    height: block / height,
  });
  Object.assign(canvas.style, {
    left: (100 * x) / width + "%",
    top: (100 * y) / height + "%",
    width: (100 * canvas.width) / width + "%",
    height: (100 * canvas.height) / height + "%",
  });
  canvas.dataset.key = key;
}
async function withCaptionImages({ state, render }) {
  const track = state.captions;
  if (!track.isEnabled || !track.cues.length) return render(null);
  const cues = await captionTimeline(state);
  if (!cues.length) return render(null);
  await document.fonts.ready;
  const { width, height } = exportDimensions(state.scene);
  const { x, y } = captionBox({ track, width, height });
  const command = "desktopCaptionImages";
  const { folder } = await engine({ command, action: "begin", ...project() });
  const canvas = document.createElement("canvas");
  try {
    let images = [],
      index = 0,
      bytes = 0;
    for (let i = 0; i <= cues.length; i++) {
      drawCaption({ canvas, track, text: i ? cues[i - 1].text : "", width, height });
      const png = canvas.toDataURL("image/png").split(",")[1];
      if (!png) throw Error("Unable to draw a caption.");
      images.push(png);
      bytes += png.length;
      if (images.length === 12 || bytes > 2 * 1024 * 1024 || i === cues.length) {
        const { count } = await engine({ command, action: "append", folder, index, images });
        index = count;
        images = [];
        bytes = 0;
      }
    }
    return await render({ folder, x, y, spans: cues.map(({ start, end }) => ({ start, end })) });
  } finally {
    canvas.width = 0;
    await engine({ command, action: "end", folder }).catch(failure);
  }
}

function captionControls({ sw }) {
  const track = edit.captions;
  const current = track.cues.find((cue) => cue.id === selectedCaption);
  const hasCues = track.cues.length > 0;
  const disabled = !transcript && !(take.microphonePath || take.systemAudioPath);
  const section = `<div class="line"><h3>Captions</h3>
    <button id="addCaption" class="quiet">${icon("plus")}Add caption</button></div>
    <div class="row"><button id="captionFromSpeech" class="grow" ${disabled || speechJob ? "disabled" : ""}>${hasCues ? "Regenerate" : "Generate"} captions</button>
    <button id="importCaptions">Import…</button><input id="subtitleFile" type="file" accept=".srt,.vtt" hidden></div>`;
  if (!hasCues) return [section];
  const editor = current
    ? `<h3>Edit caption</h3>
    <textarea id="captionText" aria-label="Edit caption text" rows="3" maxlength="1600">${esc(current.text)}</textarea>
    <div class="row times">${timeFields({ item: current, id: "caption" })}</div>
    <div class="line"><button id="deleteCaption" class="quiet">${icon("trash")}Remove</button>
      <button id="doneCaption">Done</button></div>`
    : "";
  const [[x, y], [width, height]] = track.frame || [
    [0.07, track.position === "top" ? 0.08 : 0.62],
    [0.86, 0.3],
  ];
  const placement = `<details ${track.frame ? "open" : ""} class="customCaption"><summary>Custom position</summary>
    <div class="column">
      ${[
        ["Left", x, 0, 1 - width],
        ["Top", y, 0, 1 - height],
        ["Width", width, 0.04, 1 - x],
        ["Height", height, 0.025, 1 - y],
      ]
        .map(([label, value, min, max]) =>
          slider({
            id: "subtitle" + label,
            label,
            min: Math.round(min * 100),
            max: Math.round(max * 100),
            value: Math.round(value * 100),
            unit: "%",
          }),
        )
        .join("")}
      <button id="resetCaption">Reset position</button>
    </div></details>`;
  return [
    section,
    editor,
    `${sw({ key: "isEnabled", label: "Show captions", object: track })}
    <h3>Style</h3>
    ${segment({
      key: "style",
      values: [
        { id: "outline", label: "Outline" },
        { id: "background", label: "Dark background" },
      ],
      value: track.style,
    })}
    ${choices({ key: "size", values: ["small", "medium", "large"], value: track.size })}
    ${choices({ key: "position", values: ["bottom", "top"], value: track.frame ? "" : track.position })}
    ${sw({ key: "shadow", label: "Shadow", object: track })}${placement}`,
    `<div class="line"><h3>Subtitles</h3><div class="row">
      <button id="srt" title="Export SubRip subtitles">SRT</button><button id="vtt" title="Export WebVTT subtitles">VTT</button>
     </div></div>
    <div class="cueList">${track.cues
      .map(
        (cue, i) => `<button class="cue ${cue === current ? "selected" : "quiet"}" data-cue="${i}">
      <span>${esc(cue.text)}</span><small>${precise(cue.start)} – ${precise(cue.end)}</small></button>`,
      )
      .join("")}</div>`,
  ];
}
function parseSubtitles({ text, limit }) {
  const blocks = text
    .replace(/^\uFEFF/, "")
    .replace(/\r\n?/g, "\n")
    .trim()
    .split(/\n[ \t]*\n+/);
  const clock = (value) => {
    const parts = value.match(/^(?:(\d{1,4}):)?(\d{2}):(\d{2})[,.](\d{1,3})$/);
    if (!parts || Number(parts[2]) > 59 || Number(parts[3]) > 59) throw Error("Invalid subtitle time.");
    return Number(parts[1] || 0) * 3600 + Number(parts[2]) * 60 + Number(parts[3]) + Number("0." + parts[4]);
  };
  const cues = [];
  for (const block of blocks) {
    const lines = block.trim().split("\n");
    if (/^(WEBVTT|NOTE|STYLE|REGION)(?:\s|$)/.test(lines[0])) continue;
    if (!lines[0].includes("-->")) lines.shift();
    const match = lines.shift()?.match(/^(\S+)\s+-->\s+(\S+)(?:\s+.*)?$/);
    if (!match) throw Error("Choose an SRT or WebVTT file with timed captions.");
    const start = clock(match[1]),
      end = Math.min(limit, clock(match[2]));
    const content = lines
      .join("\n")
      .trim()
      .replace(/<\/?(?:i|b|u)>/gi, "");
    if (start >= limit || !content) continue;
    if (end <= start) throw Error("A subtitle ends before it starts.");
    cues.push({ id: crypto.randomUUID(), start, end, text: content, words: [] });
  }
  if (!cues.length) throw Error("No timed captions in this recording’s range.");
  return cues.sort((a, b) => a.start - b.start);
}
async function selectCaption(cue) {
  if (focusMode) $("focus").click();
  if (playing) await togglePlay();
  choosePlaced({ kind: "caption", item: cue });
  openTextPane("captions");
  await seek(cue.start);
  $("captionText")?.scrollIntoView({ block: "nearest" });
}
function bindCaptions() {
  const track = edit.captions;
  const token = opening;
  const current = track.cues.find((cue) => cue.id === selectedCaption);
  const replace = (action) => {
    if (!track.cues.length) return action();
    modal(`<div class="stack"><h2>Replace captions?</h2>
      <p>Your current caption text and timing will be replaced. Style stays the same. You can undo this change.</p></div>
      <div class="actions"><button data-close>Cancel</button><button id="replaceCues" class="accent">Replace captions</button></div>`);
    click({
      id: "replaceCues",
      run: () => {
        $("sheet").close();
        if (token === opening) return action();
      },
    });
  };
  function install(cues) {
    if (token !== opening || track !== edit?.captions) return;
    if (!cues.length) throw Error("No speech found in this transcript.");
    selectedCaption = null;
    change(() => {
      track.cues = cues;
      track.isEnabled = true;
    });
    inspector();
  }
  click({
    id: "addCaption",
    run: async () => {
      const cue = { id: crypto.randomUUID(), ...selectionTimes(), text: "Caption", words: [] };
      change(() => {
        track.cues.push(cue);
        track.cues.sort((a, b) => a.start - b.start);
        track.isEnabled = true;
      });
      await selectCaption(cue);
      $("captionText")?.select();
    },
  });
  click({
    id: "captionFromSpeech",
    run: () =>
      replace(async () => {
        if (!transcript) await transcribe();
        if (token !== opening || !transcript) return;
        const { cues } = await engine({ command: "desktopCaptionCues", ...project() });
        install(cues);
      }),
  });
  click({ id: "importCaptions", run: () => $("subtitleFile").click() });
  $("subtitleFile").onchange = async ({ target }) => {
    const file = target.files[0];
    target.value = "";
    if (!file) return;
    try {
      if (file.size > 5 * 1024 * 1024) throw Error("Choose a subtitle file smaller than 5 MB.");
      const cues = parseSubtitles({ text: await file.text(), limit: duration });
      if (token === opening) replace(() => install(cues));
    } catch (error) {
      failure(error);
    }
  };
  if (!track.cues.length) return;
  for (const format of ["srt", "vtt"]) {
    click({
      id: format,
      run: async () => {
        await saved;
        if (token !== opening) return;
        const { name } = await engine({
          command: "exportDesktopSubtitles",
          format,
          ...project(),
          captions: track,
          cuts: edit.cuts,
          duration,
        });
        notify("Saved " + name);
        if (!init.smoke && token === opening) await reveal();
      },
    });
  }
  for (const key of ["style", "size", "position"]) {
    all("[data-" + key + "]").forEach(
      (button) =>
        (button.onclick = () => {
          change(() => {
            track[key] = button.dataset[key];
            if (key === "position") delete track.frame;
          });
          inspector();
        }),
    );
  }
  const value = (label) => Number($("subtitle" + label).value) / 100;
  for (const name of ["Left", "Top", "Width", "Height"]) {
    $("subtitle" + name).onchange = () => {
      change(
        () =>
          (track.frame = [
            [value("Left"), value("Top")],
            [value("Width"), value("Height")],
          ]),
      );
      inspector();
    };
  }
  click({
    id: "resetCaption",
    run: () => {
      change(() => delete track.frame);
      inspector();
    },
  });
  all("[data-cue]").forEach(
    (button) => (button.onclick = () => selectCaption(track.cues[Number(button.dataset.cue)]).catch(failure)),
  );
  if (!current) return;
  const field = $("captionText");
  let pendingText;
  const commit = () => {
    clearTimeout(pendingText);
    if (token !== opening || track !== edit?.captions || !field.isConnected) return;
    const text = field.value.trim();
    if (!text || text === current.text) return;
    change(() => {
      current.text = text;
      current.words = [];
    });
    const label = document.querySelector('[data-cue="' + track.cues.indexOf(current) + '"] span');
    if (label) label.textContent = text;
  };
  field.oninput = () => {
    clearTimeout(pendingText);
    pendingText = setTimeout(commit, 600);
  };
  field.onchange = () => {
    commit();
    field.value = current.text;
  };
  bindTimes({
    item: current,
    id: "caption",
    commit: (times) => {
      change(() => {
        Object.assign(current, times, { words: [] });
        track.cues.sort((a, b) => a.start - b.start);
      });
      inspector();
      seek(current.start).catch(failure);
    },
  });
  click({
    id: "doneCaption",
    run: () => {
      selectedCaption = null;
      inspector();
    },
  });
  click({
    id: "deleteCaption",
    run: () => {
      change(() => {
        track.cues.splice(track.cues.indexOf(current), 1);
        if (!track.cues.length) track.isEnabled = false;
      });
      selectedCaption = null;
      inspector();
    },
  });
}
