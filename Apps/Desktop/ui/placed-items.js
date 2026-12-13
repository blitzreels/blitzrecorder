"use strict";

let placedChoice = null,
  cancelPlacedDrag;
const itemNames = { mask: "hidden area", text: "title", caption: "caption" };

function placedCollection(kind) {
  if (kind === "mask") return edit.extras.masks;
  if (kind === "text") return edit.extras.textOverlays;
  return edit.captions.cues;
}

function placedTime(item) {
  return { start: item.start ?? 0, end: item.end || duration };
}

function resolvePlaced({ kind, id }) {
  const items = placedCollection(kind);
  const item = items.find((row) => row.id === id);
  return item ? { kind, items, item } : null;
}

function selectedPlaced() {
  return placedChoice && edit ? resolvePlaced(placedChoice) : null;
}

function placedLanes(lane) {
  function block({ item, kind }) {
    const { start, end } = placedTime(item);
    const title =
      kind === "mask"
        ? maskStyles[item.style || "cover"] + " · " + (names[item.source] || "Canvas")
        : item.text;
    const label = esc(`${title} · ${precise(railTime.output(start))} – ${precise(railTime.output(end))}`);
    const disabled = kind === "caption" && !edit.captions.isEnabled;
    return `<button type="button" class="placed ${disabled ? "muted" : ""}" data-placed="${kind}" data-id="${esc(item.id)}"
      style="${railTime.style({ start, end })}" title="${label}" aria-label="${label}" aria-pressed="${placedChoice?.kind === kind && placedChoice.id === item.id}">
      <i data-handle="start"></i><span class="ellipsis">${esc(title)}</span><i data-handle="end"></i></button>`;
  }
  const masks = arrangeItems(edit.extras.masks.map((item) => ({ ...placedTime(item), item })));
  const rows = masks.map((list, index) =>
    lane({
      name: index ? `Privacy ${index + 1}` : "Privacy",
      glyph: "privacy",
      short: true,
      body: list.map(({ item }) => block({ item, kind: "mask" })).join(""),
    }),
  );
  edit.extras.textOverlays.forEach((item, index) =>
    rows.push(
      lane({
        name: `${textNames[item.style?.preset] || "Title"} ${index + 1}`,
        glyph: "text",
        short: true,
        body: block({ item, kind: "text" }),
      }),
    ),
  );
  if (edit.captions.cues.length)
    rows.push(
      lane({
        name: "Captions",
        glyph: "text",
        short: true,
        body: edit.captions.cues.map((item) => block({ item, kind: "caption" })).join(""),
      }),
    );
  return rows.join("");
}

function choosePlaced({ kind, item }) {
  clearRange();
  selectedZoomPoint = -1;
  placedChoice = { kind, id: item.id };
  if (kind === "caption") selectedCaption = item.id;
  if (kind === "text") currentTitle = item.id;
  if (kind === "mask") {
    clearMaskGesture();
    selectedMask = item.id;
  }
  showRange();
}

async function focusPlaced({ choice, time }) {
  const token = opening;
  if (playing) await togglePlay();
  if (token !== opening || page() !== "editor") return;
  const row = resolvePlaced(choice);
  if (!row) return;
  const { kind, item } = row;
  const { start, end } = placedTime(item);
  choosePlaced(row);
  if (focusMode) $("focus").click();
  if (kind === "mask") document.querySelector('[data-tab="privacy"]').click();
  else openTextPane(kind === "caption" ? "captions" : "text");
  await seek(time >= start && time < end ? time : start);
  if (token !== opening || placedChoice?.id !== item.id) return;
  const field = kind === "caption" ? "captionText" : kind === "text" ? "titleText" : "wholeMask";
  $(field)?.scrollIntoView({ block: "nearest" });
}

function deletePlaced({ items, item }) {
  clearRange();
  if (selectedMask === item.id) selectedMask = null;
  if (currentTitle === item.id) currentTitle = null;
  if (selectedCaption === item.id) selectedCaption = null;
  change(() => items.splice(items.indexOf(item), 1));
  inspector();
}

function splitPlaced({ items, item, kind }) {
  const { start, end } = placedTime(item);
  const time = position;
  if (time <= start + 0.05 || time >= end - 0.05)
    return notify(`Move the playhead inside the ${itemNames[kind]} to split it.`);
  const right = { ...copy(item), id: crypto.randomUUID(), start: time, end };
  change(() => {
    item.end = time;
    items.splice(items.indexOf(item) + 1, 0, right);
  });
  choosePlaced({ kind, item: right });
  inspector();
}

function movePlaced({ row, timing, handle, clock }) {
  const { kind, items, item } = row;
  change(() => {
    if (kind === "caption" && handle === "move" && item.words?.length) {
      const words = movedWords({ cue: item, timing, clock });
      item.words = words;
      item.text = words
        .map((word) => word.text.trim())
        .join(" ")
        .replace(/\s+([.,!?;:…，。！？、])/g, "$1");
    }
    item.start = timing.start;
    item.end = timing.end;
    if (kind === "caption") items.sort((a, b) => a.start - b.start);
  });
}

function placedEdges(item) {
  const points = [...railEdges(), position, ...edit.extras.segments.map((segment) => segment.time)];
  for (const kind of Object.keys(itemNames)) {
    for (const other of placedCollection(kind)) {
      if (other === item) continue;
      const { start, end } = placedTime(other);
      points.push(start, end);
    }
  }
  return [...new Set(points.map(railTime.output))];
}

function beginPlacedDrag(event) {
  const button = event.target.closest("[data-placed]");
  if (!button || event.button !== 0 || !event.isPrimary || busy || cancelPlacedDrag) return;
  event.preventDefault();
  const choice = { kind: button.dataset.placed, id: button.dataset.id };
  const row = resolvePlaced(choice);
  if (!row) return;
  const handle = event.target.dataset.handle || "move";
  const clock = railTime;
  const markers = $("markers");
  const rect = markers.getBoundingClientRect();
  const item = placedTime(row.item);
  const edges = placedEdges(row.item);
  const seconds = clock.length / Math.max(rect.width, 1);
  const guide = document.createElement("i");
  guide.className = "itemGuide";
  const pointer = event.pointerId;
  let timing;
  if (event.isTrusted) button.setPointerCapture(pointer);
  function drag(e) {
    if (e.pointerId !== pointer) return;
    const dx = e.clientX - event.clientX;
    if (!timing && Math.abs(dx) < 3) return;
    timing = itemTiming({
      item,
      clock,
      delta: dx * seconds,
      handle,
      edges,
      threshold: e.ctrlKey || e.metaKey ? 0 : 6 * seconds,
    });
    button.classList.add("dragging");
    button.style.cssText = clock.style(timing);
    if (timing.guide === undefined) guide.remove();
    else {
      guide.style.left = clock.percent(timing.guide);
      markers.append(guide);
    }
  }
  function finish() {
    cancelPlacedDrag = null;
    button.onpointercancel = button.onlostpointercapture = button.onpointerup = button.onpointermove = null;
    if (button.hasPointerCapture(pointer)) button.releasePointerCapture(pointer);
    button.classList.remove("dragging");
    button.style.cssText = clock.style(item);
    guide.remove();
  }
  cancelPlacedDrag = button.onpointercancel = button.onlostpointercapture = finish;
  button.onpointermove = drag;
  button.onpointerup = (e) => {
    if (e.pointerId !== pointer) return;
    drag(e);
    finish();
    if (!button.isConnected || railTime !== clock || resolvePlaced(choice)?.item !== row.item) return;
    if (timing) movePlaced({ row, timing, handle, clock });
    const time = timing
      ? handle === "end"
        ? Math.max(timing.start, timing.end - 0.025)
        : timing.start
      : clock.source({ time: (e.clientX - rect.left) * seconds });
    focusPlaced({ choice, time }).catch(failure);
  };
}

function bindPlacedItems() {
  const lanes = $("lanes");
  lanes.addEventListener("pointerdown", beginPlacedDrag);
  lanes.addEventListener("click", (event) => {
    const button = event.target.closest("[data-placed]");
    if (!button || event.detail !== 0 || busy) return;
    focusPlaced({ choice: { kind: button.dataset.placed, id: button.dataset.id }, time: position }).catch(
      failure,
    );
  });
}
