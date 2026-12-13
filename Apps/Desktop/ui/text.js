"use strict";

const textStyles = {
  title: { size: 0.09, weight: "black", background: "none", alignment: "center" },
  caption: { size: 0.05, weight: "bold", background: "pill", alignment: "center" },
  lowerThird: { size: 0.045, weight: "semibold", background: "bar", alignment: "leading" },
};
const textNames = { title: "Title", caption: "Caption", lowerThird: "Lower third" };
const defaultStyle = (preset) => ({ preset, color: "#ffffff", ...textStyles[preset] });
const textFrame = (preset) =>
  ({
    title: { x: 0.1, y: 0.12, width: 0.8, height: 0.2 },
    caption: { x: 0.15, y: 0.78, width: 0.7, height: 0.12 },
    lowerThird: { x: 0.06, y: 0.8, width: 0.6, height: 0.1 },
  })[preset];
let textPane = "text",
  newTitle = "",
  newPreset = "title";
function openTextPane(pane) {
  if (tab !== "text") document.querySelector('[data-tab="text"]').click();
  textPane = pane;
  $("inspector").scrollTop = 0;
  inspector();
}
const pauseTitle = "Be right back";
function pauseCards(state = edit) {
  const starts = [
    { time: 0, message: state.extras.pauseMessage },
    ...state.extras.segments.map((item, index) => {
      const elapsed =
        (item.transition?.duration || 0) * (item.transition?.curve === "quick" ? 0.385727568 : 0.5);
      const next = state.extras.segments[index + 1]?.time ?? duration;
      return { time: Math.min(next, item.time + elapsed), message: item.layout.pauseMessage };
    }),
  ];
  const cards = [];
  for (const [index, entry] of starts.entries()) {
    if (!entry.message) continue;
    const end = starts[index + 1]?.time ?? (page() === "capture" ? 86400 : duration);
    if (end <= entry.time) continue;
    cards.push({
      id: "pause" + index,
      start: entry.time,
      end,
      text: entry.message,
      style: defaultStyle("title"),
      fadeSeconds: 0,
      frame: { x: 0.08, y: 0.36, width: 0.84, height: 0.28 },
    });
  }
  return cards;
}
function activePause() {
  const section = edit.extras.segments.filter((section) => section.time <= position).at(-1);
  return section ? section.layout.pauseMessage : edit.extras.pauseMessage;
}
function titleItems(state = edit) {
  return [...pauseCards(state), ...state.extras.textOverlays].filter((item) => item.text?.trim());
}
function wrapLines({ text, max, ctx }) {
  const lines = [];
  for (const paragraph of text.split("\n")) {
    let line = "";
    for (const word of paragraph.split(/\s+/)) {
      const longer = line ? line + " " + word : word;
      if (ctx.measureText(longer).width <= max) {
        line = longer;
        continue;
      }
      if (line) lines.push(line);
      line = "";
      for (const part of word) {
        if (line && ctx.measureText(line + part).width > max) {
          lines.push(line);
          line = "";
        }
        line += part;
      }
    }
    lines.push(line);
  }
  return lines;
}
function drawTitle({ item, width, height }) {
  const frame = item.frame;
  const x = Math.round(frame.x * width);
  const y = Math.round(frame.y * height);
  const w = Math.min(width, Math.max(1, Math.round(frame.width * width)));
  const h = Math.min(height, Math.max(1, Math.round(frame.height * height)));
  if (![w, h, x, y].every(Number.isFinite)) throw Error("Check the position and size of the text.");
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = h;
  const ctx = canvas.getContext("2d");
  const style = item.style;
  const weight = { regular: 400, semibold: 600, bold: 700, black: 900 }[style.weight] || 700;
  const font = (size) => `${weight} ${size}px Inter, sans-serif`;
  let size = Math.max(1, Math.min(height * style.size, h * 0.55));
  let lines = [];
  for (let tries = 0; tries < 24; tries++) {
    ctx.font = font(size);
    lines = wrapLines({ ctx, max: w - size, text: item.text.trim() });
    const needed = lines.length * size * 1.17 + size * 0.45;
    if (needed <= h || size <= 1) break;
    size = Math.max(1, size * 0.92);
  }
  const lineHeight = size * 1.17;
  const textWidth = Math.max(...lines.map((line) => ctx.measureText(line).width));
  const boxWidth = style.background === "bar" ? w : Math.min(w, textWidth + size * 0.94);
  const boxHeight = Math.min(h, lineHeight * lines.length + size * 0.43);
  const left =
    style.alignment === "leading" ? 0 : style.alignment === "trailing" ? w - boxWidth : (w - boxWidth) / 2;
  const top = (h - boxHeight) / 2;
  if (style.background !== "none") {
    ctx.fillStyle = style.background === "bar" ? "rgba(0,0,0,.76)" : "rgba(0,0,0,.68)";
    ctx.beginPath();
    ctx.roundRect(left, top, boxWidth, boxHeight, style.background === "bar" ? size * 0.12 : size * 0.32);
    ctx.fill();
  } else {
    ctx.shadowColor = "#000a";
    ctx.shadowBlur = size * 0.19;
    ctx.shadowOffsetY = size * 0.02;
  }
  ctx.fillStyle = /^#[0-9a-f]{6}$/i.test(style.color) ? style.color : "#ffffff";
  ctx.textAlign = { leading: "left", trailing: "right", center: "center" }[style.alignment] || "center";
  ctx.textBaseline = "middle";
  const start =
    style.alignment === "leading" ? size * 0.45 : style.alignment === "trailing" ? w - size * 0.45 : w / 2;
  lines.forEach((text, i) =>
    ctx.fillText(text, start, h / 2 + lineHeight * (i - (lines.length - 1) / 2) + size * 0.055, w),
  );
  return { x, y, canvas };
}
function spriteOpacity({ item, time }) {
  if (time < item.start || time >= item.end) return 0;
  if (!item.fadeSeconds) return 1;
  const fade = Math.min(item.fadeSeconds, (item.end - item.start) / 2);
  return Math.min(1, (time - item.start) / fade, (item.end - time) / fade);
}
let currentTitle;
function updateTitles() {
  const parent = $("titles");
  if (!edit || $("frame").hidden || recording || !["capture", "library", "editor"].includes(page())) {
    parent.replaceChildren();
    return;
  }
  const time = page() === "capture" ? 0 : position;
  const width = edit.scene.canvasWidth;
  const height = edit.scene.canvasHeight;
  const scale = Math.min(1, 1600 / Math.max(width, height));
  const visible = titleItems()
    .filter((item) => item.start <= time && time < item.end)
    .map(titlePreview);
  while (parent.children.length > visible.length) parent.lastChild.remove();
  for (const [i, item] of visible.entries()) {
    let canvas = parent.children[i];
    const key = JSON.stringify([item, width, height]);
    if (canvas?.dataset.key !== key) {
      const next = drawTitle({
        item,
        width: Math.round(width * scale),
        height: Math.round(height * scale),
      }).canvas;
      next.dataset.key = key;
      if (canvas) canvas.replaceWith(next);
      else parent.append(next);
      canvas = next;
      const frame = item.frame;
      Object.assign(canvas.style, {
        left: frame.x * 100 + "%",
        top: frame.y * 100 + "%",
        width: frame.width * 100 + "%",
        height: frame.height * 100 + "%",
      });
    }
    canvas.style.opacity = spriteOpacity({ item, time });
  }
}
function exportDimensions(m) {
  const { exportHeight } = m.renderSettings;
  const scale = exportHeight ? exportHeight / Math.min(m.canvasWidth, m.canvasHeight) : 1;
  const width = Math.round((m.canvasWidth * scale) / 2) * 2;
  const height = Math.round((m.canvasHeight * scale) / 2) * 2;
  return { width, height };
}
async function exportTitles(state) {
  const items = titleItems(state);
  if (!items.length) return [];
  await document.fonts.ready;
  const { width, height } = exportDimensions(state.scene);
  const graphics = [];
  let bytes = 0;
  for (const item of items) {
    const { x, y, canvas } = drawTitle({ item, width, height });
    const png = canvas.toDataURL("image/png").split(",")[1];
    if (!png) throw Error("Couldn’t render the text. Try a smaller export size.");
    bytes += png.length;
    if (bytes > 32 * 1024 * 1024)
      throw Error("Reduce the number of large text overlays or choose a smaller export size.");
    graphics.push({ x, y, start: item.start, end: item.end, fade: item.fadeSeconds || 0, png });
    canvas.width = 0;
  }
  return graphics;
}
function selectionTimes() {
  if (markIn !== null && markOut !== null && Math.abs(markOut - markIn) > 0.04)
    return { start: Math.min(markIn, markOut), end: Math.max(markIn, markOut) };
  const start = Math.min(position, Math.max(0, duration - 0.5));
  return { start, end: Math.min(duration, start + 3) };
}
function titleStyles(value) {
  return `<div class="titleStyles">${Object.entries(textNames)
    .map(
      ([id, label]) =>
        `<button class="choice ${value === id ? "active" : ""}" data-title-preset="${id}" aria-pressed="${value === id}">
      <canvas aria-hidden="true"></canvas><span>${label}</span></button>`,
    )
    .join("")}</div>`;
}
let titleStyleFrame = 0;
function refreshTitleStyles() {
  if (page() !== "editor" || !document.querySelector("[data-title-preset]")) return;
  if (playing && performance.now() - titleStyleFrame < 350) return;
  titleStyleFrame = performance.now();
  drawTitleStyles();
}
function drawTitleStyles() {
  const preview = $("frame");
  const aspect = edit.scene.canvasWidth / edit.scene.canvasHeight;
  const width = Math.max(1, Math.min(400, Math.round(600 * aspect)));
  const height = Math.max(1, Math.min(600, Math.round(width / aspect)));
  const text = ($("titleText") || $("newTitle")).value.trim().slice(0, 160) || "Your text";
  for (const button of all("[data-title-preset]")) {
    const preset = button.dataset.titlePreset;
    const canvas = button.querySelector("canvas");
    canvas.width = width;
    canvas.height = height;
    const ctx = canvas.getContext("2d");
    if (preview.complete && preview.naturalWidth) ctx.drawImage(preview, 0, 0, width, height);
    const item = { text, style: defaultStyle(preset), frame: textFrame(preset) };
    const layer = drawTitle({ item, width, height });
    ctx.drawImage(layer.canvas, layer.x, layer.y);
  }
}
function titleTiming(item) {
  return `From ${precise(item.start)} · ${Number((item.end - item.start).toFixed(2))}s long · ${textNames[item.style.preset]}`;
}
function titleControls() {
  const overlays = edit.extras.textOverlays;
  const selected = overlays.find((item) => item.id === currentTitle);
  const listing = overlays.length
    ? `<h3>In this video</h3><div class="column overlayList">
    ${[...overlays]
      .sort((a, b) => a.start - b.start)
      .map(
        (item) =>
          `<button class="quiet ${item === selected ? "selected" : ""}" data-select-title="${esc(item.id)}">
          ${icon("text")}<span class="column"><b class="ellipsis">${esc(item.text)}</b>
          <small class="ellipsis">${titleTiming(item)}</small></span>
       </button>`,
      )
      .join("")}</div>`
    : "";
  if (!selected)
    return sections(
      `<h3>Add text</h3>
    <textarea id="newTitle" rows="2" maxlength="1600" placeholder="What would you like to say?" aria-label="New text">${esc(newTitle)}</textarea>
    ${titleStyles(newPreset)}
    <button class="accent" id="addTitle" ${newTitle.trim() ? "" : "disabled"}>${icon("plus")}Add at playhead</button>`,
      listing,
    );
  const style = selected.style;
  const pickerFor = ({ key, values, label }) =>
    picker({
      id: "text" + key,
      label,
      value: style[key],
      values: values.map((id) => ({ id, label: id[0].toUpperCase() + id.slice(1) })),
    });
  const appearance = `<h3>Edit text</h3>
    <textarea id="titleText" aria-label="Overlay text" rows="2" maxlength="1600">${esc(selected.text)}</textarea>
    ${titleStyles(style.preset)}
    <details class="textMore"><summary>Style &amp; position</summary><div class="stack textControls">
    <div class="row">${pickerFor({ key: "weight", values: ["regular", "semibold", "bold", "black"], label: "Weight" })}
    <input id="textcolor" type="color" aria-label="Text color" value="${esc(style.color)}"></div>
    <div class="row">${pickerFor({ key: "alignment", values: ["leading", "center", "trailing"], label: "Alignment" })}${pickerFor({ key: "background", values: ["none", "pill", "bar"], label: "Background" })}</div>
    ${slider({ id: "textsize", label: "Size", value: style.size * 100, min: 1, step: 0.5, max: 20, unit: "%" })}
    ${Object.entries({ x: "Horizontal", y: "Vertical", width: "Width", height: "Height" })
      .map(([id, label]) =>
        slider({
          id: "text" + id,
          label,
          min: ["x", "y"].includes(id) ? 0 : id === "width" ? 4 : 2.5,
          max: 100,
          value: selected.frame[id] * 100,
          unit: "%",
        }),
      )
      .join("")}
    </div></details>`;
  const timing = `<h3>When</h3><div class="row times">${timeFields({ item: selected, id: "title" })}</div>
    ${toggle({ id: "fadeText", label: "Fade in and out", on: selected.fadeSeconds > 0 })}
    <div id="fadeTime" ${selected.fadeSeconds > 0 ? "" : "hidden"}>${slider({ id: "textfade", label: "Fade", min: 0, max: 1.5, step: 0.05, value: selected.fadeSeconds, unit: " s" })}</div>
    <div class="line"><button class="quiet" id="removeTitle">${icon("trash")}Remove</button><button id="finishTitle">Done</button></div>`;
  return sections(appearance, timing, listing);
}
function timeFields({ item, id }) {
  return ["start", "end"]
    .map(
      (key) =>
        `<label class="column grow">${key === "start" ? "Start" : "End"} (s)<input id="${id}${key}" type="number" step=".01" min="0" max="${duration}" value="${Number(item[key].toFixed(3))}"></label>`,
    )
    .join("");
}
function bindTimes({ item, id, commit }) {
  for (const key of ["start", "end"]) {
    const field = $(id + key);
    field.onchange = () => {
      const next = { start: item.start, end: item.end, [key]: Number(field.value) };
      if (!field.value || next.start < 0 || next.end > duration || next.end - next.start < 0.01) {
        notify("End must be after start and within the recording.");
        field.value = item[key];
        return;
      }
      commit(next);
    };
  }
}
function bindTitles() {
  const list = edit.extras.textOverlays;
  const item = list.find((row) => row.id === currentTitle);
  const field = $("titleText") || $("newTitle");
  function refresh() {
    inspector();
    timeline();
  }
  function finish() {
    currentTitle = null;
    if (placedChoice?.kind === "text") clearRange();
    refresh();
  }
  async function selectTitle(selected) {
    const token = opening;
    if (playing) await togglePlay();
    if (token !== opening || !edit.extras.textOverlays.includes(selected)) return;
    choosePlaced({ kind: "text", item: selected });
    $("inspector").scrollTop = 0;
    refresh();
    await seek(selected.start + Math.min(0.3, (selected.end - selected.start) / 2));
  }
  for (const button of all("[data-select-title]")) {
    button.onclick = () => {
      const selected = list.find((row) => row.id === button.dataset.selectTitle);
      if (selected) selectTitle(selected).catch(failure);
    };
  }
  for (const button of all("[data-title-preset]")) {
    button.onclick = () => {
      const preset = button.dataset.titlePreset;
      if (item) {
        if (preset === item.style.preset) return;
        change(() => {
          item.style = defaultStyle(preset);
          item.frame = textFrame(preset);
        });
      } else newPreset = preset;
      inspector();
    };
  }
  drawTitleStyles();
  field.oninput = () => {
    if (!item) {
      newTitle = field.value;
      $("addTitle").disabled = !newTitle.trim();
    } else updateTitles();
    drawTitleStyles();
  };
  field.onkeydown = (e) => {
    if (e.isComposing) return;
    if (e.key === "Enter" && !e.shiftKey) {
      e.preventDefault();
      if (item) field.blur();
      else $("addTitle").click();
    } else if (e.key === "Escape" && item) {
      e.preventDefault();
      field.value = item.text;
      field.blur();
      updateTitles();
      drawTitleStyles();
    }
  };
  if (!item) {
    click({
      id: "addTitle",
      run: async () => {
        const text = field.value.trim();
        if (!text || !duration) return;
        const start = Math.min(Math.max(0, position), Math.max(0, duration - 0.5));
        const added = {
          id: crypto.randomUUID(),
          start,
          end: Math.min(duration, start + 3),
          text,
          style: defaultStyle(newPreset),
          frame: textFrame(newPreset),
          fadeSeconds: 0.25,
        };
        newTitle = "";
        change(() => list.push(added));
        await selectTitle(added);
      },
    });
    return;
  }
  field.onchange = () => {
    const text = field.value.trim();
    field.value = text || item.text;
    if (!text || item.text === text) {
      drawTitleStyles();
      updateTitles();
      return;
    }
    change(() => (item.text = text));
    const row = document.querySelector("[data-select-title].selected b");
    if (row) row.textContent = text;
    timeline();
  };
  for (const key of ["size", "weight", "color", "alignment", "background"]) {
    $("text" + key).onchange = (e) => {
      const value = e.target.value;
      change(() => {
        item.style[key] = key === "size" ? Number(value) / 100 : value;
      });
    };
  }
  for (const key of ["x", "y", "width", "height"])
    $("text" + key).onchange = (e) => {
      change(() => {
        const f = item.frame;
        f[key] = Number(e.target.value) / 100;
        f.x = Math.min(1 - f.width, f.x);
        f.y = Math.min(1 - f.height, f.y);
      });
      for (const axis of ["x", "y"]) {
        $("text" + axis).value = Math.round(item.frame[axis] * 100);
        $("text" + axis).dispatchEvent(new Event("input", { bubbles: true }));
      }
    };
  const setFade = (value) => {
    change(() => (item.fadeSeconds = value));
    $("fadeTime").hidden = !value;
    $("fadeText").classList.toggle("on", !!value);
    $("fadeText").setAttribute("aria-checked", String(!!value));
    $("textfade").value = value;
    $("textfade").dispatchEvent(new Event("input", { bubbles: true }));
  };
  $("textfade").onchange = (e) => setFade(Number(e.target.value));
  click({ id: "fadeText", run: () => setFade(item.fadeSeconds ? 0 : 0.25) });
  bindTimes({
    item,
    id: "title",
    commit: (times) => {
      change(() => Object.assign(item, times));
      const line = document.querySelector("[data-select-title].selected small");
      if (line) line.textContent = titleTiming(item);
      timeline();
    },
  });
  click({ id: "finishTitle", run: finish });
  click({
    id: "removeTitle",
    run: () => {
      change(() => list.splice(list.indexOf(item), 1));
      finish();
    },
  });
}
