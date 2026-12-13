"use strict";

let pickedRanges, speechStrip, speechObserver, lastSpokenButton;

function selectionItems() {
  if (pickedRanges) return pickedRanges;
  if (markIn === null || markOut === null || markIn === markOut) return null;
  const anchor = { start: Math.min(markIn, markOut), end: Math.max(markIn, markOut) };
  return { anchor, ranges: [anchor] };
}

function pickTimelineItems({ event, target, items }) {
  const toggle = event.ctrlKey || event.metaKey;
  const next = clickRanges({ current: selectionItems(), target, items, extend: event.shiftKey, toggle });
  clearRange();
  selectedZoomPoint = -1;
  selectedMask = null;
  pickedRanges = next;
  if (next) {
    const merged = mergeSelection(next.ranges);
    if (merged.length === 1) {
      markIn = merged[0].start;
      markOut = merged[0].end;
    }
  }
  showRange();
}

function selectSpoken({ event, target }) {
  const items = speechStrip.layout.runs.map((run) => run.item);
  pickTimelineItems({ event, target, items });
  if (!(event.ctrlKey || event.metaKey || event.shiftKey)) {
    const start = railTime.source({ time: railTime.output(target.start) });
    seek(start).catch(failure);
  }
}

function transcriptLane() {
  speechObserver?.disconnect();
  speechStrip = null;
  const items = timedTranscript({ transcript, duration, cuts: edit.cuts });
  if (items.length) {
    speechStrip = {
      items,
      layout: transcriptLayout({ items, clock: railTime }),
      hover: null,
      selected: [],
      frame: 0,
    };
    return '<canvas id="speechStrip" role="img" aria-label="Timed transcript. Select words on the timeline or in the Text inspector."></canvas>';
  }
  if (transcript?.text) return esc(transcript.text);
  return playback.hasAudio
    ? `<button id="generate" ${speechJob ? "disabled" : ""}>${speechJob === take.directory ? "Transcribing…" : "Generate transcript"}</button>`
    : "No audio to transcribe";
}

function speechAt({ event, time }) {
  const lane = $("speechStrip");
  if (!lane || !speechStrip) return null;
  const area = lane.getBoundingClientRect();
  if (event.clientY < area.top || event.clientY >= area.bottom) return null;
  return speechStrip.layout.hit(time);
}

function bindSpeechStrip() {
  const canvas = $("speechStrip");
  const strip = speechStrip;
  if (!canvas || !strip) return;
  const marker = $("markers");
  const scroll = $("scroll");
  const parent = canvas.parentElement;
  const draw = () => {
    if (speechStrip !== strip || !canvas.isConnected || strip.frame) return;
    strip.frame = setTimeout(() => {
      strip.frame = 0;
      if (speechStrip === strip && canvas.isConnected) paintTranscript({ canvas, parent, scroll, strip });
    }, 16);
  };
  strip.draw = draw;
  scroll.addEventListener("scroll", draw, { passive: true });
  speechObserver = new ResizeObserver(draw);
  speechObserver.observe(parent);
  const hover = (item) => {
    if (item === strip.hover) return;
    strip.hover = item;
    marker.title = item
      ? `${item.text} · ${precise(railTime.output(item.start))} – ${precise(railTime.output(item.end))}`
      : "";
    marker.style.cursor = item ? "pointer" : "";
    draw();
  };
  marker.addEventListener("pointermove", (event) => {
    if (event.buttons) return hover(null);
    const rect = marker.getBoundingClientRect();
    const time = ((event.clientX - rect.left) * railTime.length) / rect.width;
    hover(speechAt({ event, time }));
  });
  marker.addEventListener("pointerleave", () => hover(null));
  paintTranscript({ canvas, parent, scroll, strip });
}

function paintTranscript({ canvas, parent, scroll, strip }) {
  const width = Math.min(parent.clientWidth, scroll.clientWidth);
  const height = parent.clientHeight;
  if (!width || !height || !railTime.length) return;
  const offset = Math.min(scroll.scrollLeft, Math.max(0, parent.clientWidth - width));
  const density = parent.clientWidth / railTime.length;
  const scale = window.devicePixelRatio || 1;
  canvas.style.left = offset + "px";
  canvas.style.width = width + "px";
  canvas.width = Math.ceil(width * scale);
  canvas.height = Math.ceil(height * scale);
  const ctx = canvas.getContext("2d");
  ctx.scale(scale, scale);
  const style = getComputedStyle(canvas);
  const accent = style.getPropertyValue("--accent").trim();
  const text = style.getPropertyValue("--text").trim();
  const runs = strip.layout.visible({ start: offset / density, end: (offset + width) / density, density });
  ctx.font = "600 11px Inter,sans-serif";
  ctx.textBaseline = "middle";
  const selected = strip.selected;
  let index = 0;
  for (const run of runs) {
    const hovered = run.items.includes(strip.hover);
    while (index < selected.length && selected[index].end <= run.items[0].start) index++;
    const active = index < selected.length && selected[index].start < run.items.at(-1).end;
    const silent = run.kind === "silence";
    const tint = silent ? "#ff5959" : accent;
    const inset = run.width >= 8 ? 0.5 : 0;
    const x = run.x - offset;
    ctx.beginPath();
    ctx.roundRect(x + inset, 2, Math.max(1, run.width - 2 * inset), height - 4, run.width >= 8 ? 3 : 0);
    ctx.fillStyle = tint;
    ctx.globalAlpha = silent ? (active || hovered ? 0.32 : 0.18) : active || hovered ? 0.22 : 0.09;
    ctx.fill();
    ctx.globalAlpha = 1;
    if (active || hovered) {
      ctx.strokeStyle = silent || hovered ? tint : text;
      ctx.lineWidth = hovered ? 2 : 1;
      ctx.stroke();
    }
    if (run.width < 28) continue;
    const label = run.items.map((item) => item.text).join(" ");
    if (ctx.measureText(label).width > run.width - 8) continue;
    ctx.fillStyle = active && !silent ? text : tint;
    ctx.fillText(label, x + 5, height * 0.5 + 1);
  }
}

function refreshSpokenSelection() {
  if (!speechStrip) return;
  const ranges = selectionItems()?.ranges || [];
  speechStrip.selected = mergeSelection(ranges);
  speechStrip.draw?.();
  const picked = new Set(ranges.filter((item) => item.kind === "word").map((item) => item.index));
  const words = $("inspector").querySelector(".words");
  if (!words) return;
  for (const node of words.querySelectorAll(".picked")) node.classList.remove("picked");
  for (const index of picked) words.querySelector(`[data-word="${index}"]`)?.classList.add("picked");
}

function updateSpokenWord() {
  if (lastSpokenButton && !lastSpokenButton.isConnected) lastSpokenButton = null;
  const words = transcript?.words;
  let a = 0,
    b = words?.length || 0;
  while (a < b) {
    const mid = (a + b) >>> 1;
    if (words[mid].startTime <= position) a = mid + 1;
    else b = mid;
  }
  const i = a - 1;
  if (
    lastSpokenButton?.isConnected &&
    i >= 0 &&
    position < words[i].endTime &&
    Number(lastSpokenButton.dataset.word) === i
  )
    return;
  const node =
    i >= 0 && position < words[i].endTime ? document.querySelector(`.words [data-word="${i}"]`) : null;
  if (lastSpokenButton !== node) {
    lastSpokenButton?.classList.remove("hot");
    node?.classList.add("hot");
    lastSpokenButton = node;
  }
}
