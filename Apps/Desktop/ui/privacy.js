"use strict";

const privacyCanvas = $("privacyCanvas");
const wholeFrame = { x: 0, y: 0, width: 1, height: 1 };
const canvasLayer = { id: "canvas", source: "canvas", frame: wholeFrame, uv: wholeFrame };
const maskStyles = { cover: "Black box", blur: "Blur" };
const activeMask = () => edit.extras.masks.find((mask) => mask.id && mask.id === selectedMask);
let selectedMask,
  drawStyle,
  privacyDrag,
  geometryTicket = 0,
  geometryFrame,
  geometryTimer,
  maskLayers = [];

function privacyTab() {
  return page() === "editor" && tab === "privacy" && edit && playback;
}
function clearMaskGesture() {
  if (privacyDrag && privacyCanvas.hasPointerCapture(privacyDrag.pointerId))
    privacyCanvas.releasePointerCapture(privacyDrag.pointerId);
  privacyDrag = drawStyle = null;
}
function resetPrivacy() {
  clearMaskGesture();
  selectedMask = geometryFrame = null;
  geometryTicket++;
  clearTimeout(geometryTimer);
  maskLayers = [];
  privacyCanvas.hidden = true;
  privacyCanvas.replaceChildren();
}
function maskSelection() {
  if (markIn == null || markOut == null || Math.abs(markOut - markIn) < 0.035) return null;
  return { start: Math.min(markIn, markOut), end: Math.max(markIn, markOut) };
}
function maskVisible(mask) {
  return position >= (mask.start ?? 0) && position < (mask.end || duration);
}
function privacyInspector() {
  const { masks, browserPrivacy } = edit.extras;
  const selected = activeMask();
  const index = masks.indexOf(selected);
  const title = (mask) => maskStyles[mask.style || "cover"] + " on " + (names[mask.source] || "Canvas");
  const sources = [
    ...["screen", "camera"].filter(has).map((id) => ({ id, label: names[id] })),
    ...(metadata.isMacProject ? [] : [{ id: "canvas", label: "Entire canvas" }]),
  ];
  const style = drawStyle || selected?.style;
  const prompt = drawStyle
    ? `<div class="line"><div class="column grow"><strong>Draw a box on the video</strong>
    <small>Click and drag over the private part.</small></div><button id="cancelMask">Cancel</button></div>`
    : selected
      ? `<button id="addMask">${icon("plus")}Add another area</button>`
      : `<p>Choose how to hide it, then draw a box on the video. ${maskSelection() ? "It covers your selection." : "It lasts 30 seconds from the playhead."}</p>`;
  const tiles = Object.entries(maskStyles)
    .map(
      ([id, label]) =>
        `<button data-mask-style="${id}" class="choice ${style === id ? "active" : ""}" aria-pressed="${style === id}"><span class="maskSample ${id}"><span>jane@example.com</span></span>${label}</button>`,
    )
    .join("");
  return sections(
    !selected && !drawStyle && has("screen")
      ? `${toggle({ id: "browserShield", label: "Blur browser toolbar", on: browserPrivacy?.options.enabled })}
      ${browserPrivacy?.options.enabled ? toggle({ id: "bookmarks", label: "Include bookmarks", on: browserPrivacy.options.bookmarks }) : ""}`
      : "",
    !selected && !drawStyle ? scanPanel() : "",
    `<h3>${selected ? "Style" : "Hide an area"}</h3><div class="maskChoices">${tiles}</div>${prompt}`,
    selected
      ? `<div class="line"><h3>When</h3><button class="quiet" id="showMask${index}">Show</button></div>
      <div class="timing">
        <label>From (s)<input type="number" step="0.01" value="${Number((selected.start || 0).toFixed(3))}" min="0" max="${duration}" id="maskStart${index}"></label>
        <label>To (s)<input type="number" step="0.01" value="${Number((selected.end || duration).toFixed(3))}" min="0" max="${duration}" id="maskEnd${index}"></label>
      </div>
      <div class="line"><button class="quiet grow" id="rangeMask${index}">Use selection</button><button class="quiet grow" id="wholeMask">Entire recording</button></div>
      <div class="line"><strong class="grow">Follow</strong>${picker({ id: "maskSource" + index, label: "Layer", values: sources, value: selected.source || "canvas" })}</div>
      ${selected.source === "camera" && playback.inputs["camera-2"] ? "<small>Applies to all camera angles.</small>" : ""}
      <details class="maskPrecision"><summary>Position and size</summary>${Object.entries({
        x: "Left",
        y: "Top",
        width: "Width",
        height: "Height",
      })
        .map(([key, label]) =>
          slider({
            label,
            id: "mask" + index + key,
            min: key.length === 1 ? 0 : 0.5,
            max: 100,
            step: 0.1,
            value: selected[key] * 100,
            unit: "%",
          }),
        )
        .join("")}</details>`
      : "",
    masks.length
      ? `<h3>Hidden areas</h3>${masks
          .map(
            (mask, i) => `<div class="line maskRow">
      <button class="grow ${i === index ? "active" : ""}" data-select-mask="${i}" aria-pressed="${i === index}"><span class="column"><strong>${esc(title(mask))}</strong><small>${precise(mask.start)} – ${precise(mask.end || duration)}</small></span></button>
      <button class="quiet" data-drop-mask="${i}" title="Delete hidden area" aria-label="Delete hidden area">${icon("trash")}</button></div>`,
          )
          .join("")}`
      : "",
  );
}

async function beginMask(style) {
  if (playing) await togglePlay();
  if (!privacyTab()) return;
  clearMaskGesture();
  selectedMask = null;
  placedChoice = null;
  showRange();
  drawStyle = style;
  const range = maskTime({ clock: railTime, playhead: position, selection: maskSelection() });
  if (position < range.start || position >= range.end) await seek(range.start);
  inspector();
}
function removeMask(mask) {
  const index = edit.extras.masks.indexOf(mask);
  if (index < 0) return;
  if (mask.id === selectedMask) selectedMask = null;
  change(() => edit.extras.masks.splice(index, 1));
  inspector();
}
async function selectMask(mask) {
  if (playing) await togglePlay();
  if (!privacyTab() || !edit.extras.masks.includes(mask)) return;
  choosePlaced({ kind: "mask", item: mask });
  if (!maskVisible(mask)) await seek(Math.min((mask.start || 0) + 0.01, mask.end || duration));
  inspector();
}
function bindPrivacy() {
  bindScan();
  const masks = edit.extras.masks;
  const mask = activeMask();
  for (const button of all("[data-mask-style]")) {
    button.onclick = () => {
      const style = button.dataset.maskStyle;
      if (!mask) return beginMask(style).catch(failure);
      if (mask.style !== style) change(() => (mask.style = style));
      inspector();
    };
  }
  all("[data-select-mask]").forEach(
    (button) => (button.onclick = () => selectMask(masks[Number(button.dataset.selectMask)]).catch(failure)),
  );
  all("[data-drop-mask]").forEach(
    (button) => (button.onclick = () => removeMask(masks[Number(button.dataset.dropMask)])),
  );
  if (drawStyle)
    click({
      id: "cancelMask",
      run: () => {
        clearMaskGesture();
        inspector();
      },
    });
  if (!mask) return;
  const i = masks.indexOf(mask);
  click({ id: "addMask", run: () => beginMask(mask.style || "cover") });
  click({ id: "showMask" + i, run: () => seek(((mask.start || 0) + (mask.end || duration)) / 2) });
  const setTime = async ({ start, end }) => {
    if (!(start >= 0 && end > start && end <= duration + 0.001)) notify("Set a range inside the recording.");
    else {
      change(() => Object.assign(mask, { start, end: Math.min(duration, end) }));
      if (!maskVisible(mask)) await seek(start);
    }
    inspector();
  };
  click({ id: "wholeMask", run: () => setTime({ start: 0, end: duration }) });
  click({
    id: "rangeMask" + i,
    run: () => {
      const range = maskSelection();
      return range ? setTime(range) : notify("Mark the start with I and the end with O.");
    },
  });
  for (const key of ["Start", "End"])
    $("mask" + key + i).onchange = () =>
      setTime({
        start: $("maskStart" + i).valueAsNumber,
        end: $("maskEnd" + i).valueAsNumber,
      }).catch(failure);
  $("maskSource" + i).onchange = ({ target }) => {
    change(() => (mask.source = target.value));
    inspector();
  };
  const preciseControls = document.querySelector(".maskPrecision");
  for (const [key, paired] of Object.entries({ x: "width", y: "height", width: "x", height: "y" })) {
    $("mask" + i + key).onchange = ({ target }) => {
      const value = Number(target.value) / 100;
      change(() => (mask[key] = clamp({ value, min: key.length === 1 ? 0 : 0.005, max: 1 - mask[paired] })));
      inspector();
      document.querySelector(".maskPrecision").open = preciseControls.open;
    };
  }
}

function paintMasks() {
  const nodes = [];
  const masks = edit.extras.masks;
  for (const layer of [...maskLayers, canvasLayer]) {
    for (const [index, mask] of masks.entries()) {
      if ((mask.source || "canvas") !== layer.source || !maskVisible(mask)) continue;
      const frame = maskBox({ mask, layer });
      if (!frame) continue;
      const node = document.createElement("div");
      node.className = "privacyBox" + (activeMask() === mask ? " chosen" : "");
      node.dataset.area = index;
      node.dataset.channel = layer.id;
      node.innerHTML = handles.map((id) => `<i data-grip="${id}"></i>`).join("");
      paintLayer({ node, box: frame, pad: 0 });
      nodes.push(node);
    }
  }
  privacyCanvas.classList.toggle("drawing", !!drawStyle);
  privacyCanvas.replaceChildren(...nodes);
}

function showMaskOverlay() {
  if (!privacyTab() || playing || $("frame").hidden) {
    if (!privacyCanvas.hidden || geometryFrame != null) {
      geometryFrame = null;
      geometryTicket++;
      clearTimeout(geometryTimer);
      privacyCanvas.hidden = true;
      clearMaskGesture();
    }
    return;
  }
  if (privacyDrag) return;
  if (geometryFrame === position) {
    paintMasks();
    return;
  }
  geometryFrame = position;
  const ticket = ++geometryTicket;
  clearTimeout(geometryTimer);
  privacyCanvas.hidden = true;
  geometryTimer = setTimeout(async () => {
    try {
      const data = await engine({
        command: "desktopGeometry",
        ...project(),
        scene: edit.scene,
        extras: edit.extras,
        zoomEvents: zoomEvents(),
        inputs: playback.inputs,
        time: position,
      });
      if (ticket !== geometryTicket || !privacyTab() || playing) return;
      maskLayers = data.layers;
      privacyCanvas.hidden = false;
      paintMasks();
    } catch (error) {
      if (ticket === geometryTicket) failure(error);
    }
  }, 16);
}
function maskDragStart(event) {
  if (event.button !== 0 || busy || playing || privacyDrag || privacyCanvas.hidden) return;
  const node = event.target.closest("[data-area]");
  const original = !drawStyle && node ? edit.extras.masks[Number(node.dataset.area)] : null;
  if (!drawStyle && !original) {
    selectedMask = null;
    inspector();
    return;
  }
  const rect = privacyCanvas.getBoundingClientRect();
  const local = (e) => ({ x: (e.clientX - rect.left) / rect.width, y: (e.clientY - rect.top) / rect.height });
  const layer = original
    ? [...maskLayers, canvasLayer].find((l) => l.id === node.dataset.channel)
    : [...maskLayers].reverse().find((l) => maskPoint({ point: local(event), layer: l }).inside);
  if (!layer) return notify("Start on the screen or camera image.");
  event.preventDefault();
  const handle = original ? event.target.dataset.grip || "" : "";
  const first = maskPoint({ point: local(event), layer });
  const draft = document.createElement("div");
  draft.className = "privacyBox draft " + (drawStyle || original.style || "cover");
  if (original) choosePlaced({ kind: "mask", item: original });
  privacyCanvas.append(draft);
  if (event.isTrusted) privacyCanvas.setPointerCapture(event.pointerId);
  privacyDrag = {
    pointerId: event.pointerId,
    first,
    layer,
    original,
    handle,
    draft,
    local,
    style: drawStyle,
    position,
  };
  maskDragMove(event);
}
function maskDragMove(event) {
  if (!privacyDrag || event.pointerId !== privacyDrag.pointerId) return;
  const { first, original, layer, handle, draft, local } = privacyDrag;
  const point = maskPoint({ point: local(event), layer });
  const frame = maskGesture({ first, point, original, handle });
  privacyDrag.frame = frame;
  const box = maskBox({ mask: frame, layer });
  draft.hidden = !box;
  if (box) paintLayer({ node: draft, box, pad: 0 });
}
function maskDragEnd(event) {
  if (!privacyDrag || privacyDrag.pointerId !== event.pointerId) return;
  maskDragMove(event);
  const { original, layer, style, frame, position: at } = privacyDrag;
  privacyDrag = null;
  if (event.type === "pointerup" && frame.width >= 0.005 && frame.height >= 0.005) {
    if (original) {
      if (["x", "y", "width", "height"].some((field) => Math.abs(original[field] - frame[field]) > 1e-6)) {
        change(() => Object.assign(original, frame));
      }
    } else {
      const area = maskTime({ clock: railTime, playhead: at, selection: maskSelection() });
      selectedMask = crypto.randomUUID();
      drawStyle = null;
      change(() =>
        edit.extras.masks.push({ id: selectedMask, source: layer.source, style, ...frame, ...area }),
      );
    }
  }
  inspector();
}
function maskShortcut(key) {
  if (!privacyTab()) return false;
  if (key === "escape" && (privacyDrag || drawStyle || selectedMask)) {
    clearMaskGesture();
    selectedMask = null;
    clearRange();
    showRange();
    inspector();
    return true;
  }
  if (privacyDrag || drawStyle) return true;
  if (selectedPlaced() || pickedRanges || selectedTrack || markIn !== null || markOut !== null) return false;
  if ((key === "delete" || key === "backspace") && activeMask()) {
    removeMask(activeMask());
    return true;
  }
  return false;
}
privacyCanvas.onpointerdown = maskDragStart;
privacyCanvas.onpointermove = maskDragMove;
privacyCanvas.onpointerup = privacyCanvas.onpointercancel = privacyCanvas.onlostpointercapture = maskDragEnd;
