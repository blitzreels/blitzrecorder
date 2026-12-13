"use strict";

const handles = ["nw", "n", "ne", "e", "se", "s", "sw", "w"];
let draggingLayer = null;
const placement = $("placement");

const frameKeys = ["screen", "camera", "secondCamera"];
const sourceKey = (key) => (key === "secondCamera" ? "camera" : key);
function frameTrack(key) {
  if (key === "screen") return key;
  const angle = angles()[key + "Angle"];
  return angle === 1 ? "camera" : "camera-" + angle;
}
function layerMedia(key) {
  if (page() !== "capture") return playback?.inputs?.[frameTrack(key)];
  if (key === "screen" && capture.region) return capture.region;
  const source = sourceKey(key);
  const id =
    source === "screen"
      ? capture.screen
      : [capture.camera, ...secondaryInputs("camera")][angles()[key + "Angle"] - 1];
  return init.devices[source]?.find((item) => item.id === id);
}
function canPlace({ key, scene }) {
  if (!scene[key + "Enabled"] || !scene[key + "Frame"] || scene[key + "Opacity"] === 0) return false;
  if (key === "secondCamera")
    return cameraChoices().length > 1 && !edit.extras.hiddenVideoSources?.includes("Second Camera");
  return has(key) && !isHidden(key);
}
function fitLayer({ scene, key }) {
  const box = { ...scene[key + "Frame"] };
  const media = layerMedia(key);
  const circle = key === "camera" && scene.cameraShape === "circle";
  const ratio = circle
    ? 1
    : scene[key + "ContentMode"] === "fit" && media?.height
      ? media.width / media.height
      : 0;
  if (ratio > 0) {
    const target = (ratio * scene.canvasHeight) / scene.canvasWidth;
    const width = Math.min(box.width, box.height * target);
    const height = Math.min(box.height, box.width / target);
    box.x += (box.width - width) / 2;
    box.y += (box.height - height) / 2;
    box.width = width;
    box.height = height;
  }
  return box;
}

function paintLayer({ node, box, pad }) {
  const scale = 1 - 2 * pad;
  Object.assign(node.style, {
    left: 100 * (pad + box.x * scale) + "%",
    top: 100 * (pad + box.y * scale) + "%",
    width: 100 * box.width * scale + "%",
    height: 100 * box.height * scale + "%",
  });
}

function updatePlacement() {
  showMaskOverlay();
  updateTextCanvas();
  if (draggingLayer) return;
  const capturePage = page() === "capture";
  const off =
    !edit ||
    recording ||
    playing ||
    $("frame").hidden ||
    (!capturePage && (page() !== "editor" || tab === "privacy")) ||
    activePause() ||
    (capturePage && !enabledPreview());
  placement.hidden = !!off;
  if (off) return;
  const scene = currentScene();
  const moved = !capturePage && edit.extras.smartCamera && zoomAtPlayhead();
  const order = [...scene.layerOrder];
  if (!order.includes("secondCamera")) order.splice(order.indexOf("camera") + 1, 0, "secondCamera");
  for (const node of placement.querySelectorAll("[data-place]")) {
    const key = node.dataset.place;
    node.hidden = !canPlace({ key, scene }) || (key === "camera" && moved);
    if (node.hidden) continue;
    node.style.zIndex = String(1 + order.indexOf(key));
    paintLayer({ node, box: fitLayer({ scene, key }), pad: scene.canvasPadding });
  }
}

function snapEdge({ value, extent, stops, threshold, handle }) {
  let nearest = threshold;
  let aligned = value;
  let guide;
  for (const anchor of handle ? [0] : [0, extent / 2, extent]) {
    for (const stop of stops) {
      const offset = stop - anchor - value;
      if (Math.abs(offset) < nearest) {
        nearest = Math.abs(offset);
        aligned = value + offset;
        guide = stop;
      }
    }
  }
  return { value: aligned, guide };
}

function moveEdge({ box, axis, extent, from, to, change, other, handle, threshold }) {
  const leading = handle.includes(from),
    trailing = handle.includes(to);
  if (handle && !leading && !trailing) return;
  const stops = [0, 0.5, 1];
  for (const frame of other || [])
    stops.push(frame[axis], frame[axis] + frame[extent] / 2, frame[axis] + frame[extent]);
  const start = box[axis],
    end = start + box[extent];
  const aligned = snapEdge({
    value: (trailing ? end : start) + change,
    extent: box[extent],
    stops,
    threshold,
    handle,
  });
  const min = Math.min(0.055, box[extent]);
  if (leading) {
    box[axis] = clamp({ value: aligned.value, max: end - min });
    box[extent] = end - box[axis];
  } else if (trailing) {
    box[extent] = clamp({ value: aligned.value - start, min, max: 1 - start });
  } else box[axis] = clamp({ value: aligned.value, max: 1 - box[extent] });
  return aligned.guide;
}

function movedFrame({ frame, key, dx, dy, pixels, handle, other, snap }) {
  const box = { ...frame };
  const x = moveEdge({
    box,
    axis: "x",
    extent: "width",
    from: "w",
    to: "e",
    change: dx,
    other,
    handle,
    threshold: snap ? 6 / pixels.width : 0,
  });
  const y = moveEdge({
    box,
    axis: "y",
    extent: "height",
    from: "n",
    to: "s",
    change: dy,
    other,
    handle,
    threshold: snap ? 6 / pixels.height : 0,
  });
  return { box, key, x, y };
}

function savePlacement({ key, box }) {
  const scene = edit.extras.segments.filter((part) => part.time <= position).at(-1)?.layout || edit.scene;
  change(() => {
    scene[key + "Frame"] = box;
  });
  if (page() === "capture") captureChrome();
  else if (tab === "layout") inspector();
  updatePlacement();
}

function selectPlacement(node) {
  placement.querySelector(".chosen")?.classList.remove("chosen");
  if (!node) return;
  node.classList.add("chosen");
  if (page() === "capture" && captureInspector && layer !== sourceKey(node.dataset.place)) {
    layer = sourceKey(node.dataset.place);
    inspector();
  }
}

function beginPlacement(event) {
  if (event.button !== 0 || draggingLayer || busy || playing || recording) return;
  const node = event.currentTarget;
  if (page() === "editor" && placedChoice) {
    clearRange();
    showRange();
  }
  const key = node.dataset.place;
  const scene = currentScene();
  const frame = fitLayer({ scene, key });
  const other = frameKeys
    .filter((source) => source !== key && canPlace({ key: source, scene }))
    .map((source) => fitLayer({ scene, key: source }));
  const bounds = $("stage").getBoundingClientRect();
  const pad = scene.canvasPadding;
  const pixels = { width: bounds.width * (1 - 2 * pad), height: bounds.height * (1 - 2 * pad) };
  const handle = event.target.dataset.grip || "";
  const token = opening;
  const section = selectedSection();
  let result;
  selectPlacement(node);
  node.setPointerCapture(event.pointerId);
  node.focus({ preventScroll: true });
  draggingLayer = node;
  node.onpointermove = (move) => {
    const dx = move.clientX - event.clientX,
      dy = move.clientY - event.clientY;
    if (!result && Math.max(Math.abs(dx), Math.abs(dy)) < 2) return;
    result = movedFrame({
      frame,
      key,
      dx: dx / pixels.width,
      dy: dy / pixels.height,
      pixels,
      handle,
      other,
      snap: !move.altKey,
    });
    node.classList.add("drag");
    paintLayer({ node, box: result.box, pad });
    for (const axis of ["x", "y"]) {
      const line = $("snap" + axis);
      line.hidden = result[axis] === undefined;
      if (!line.hidden)
        line.style[axis === "x" ? "left" : "top"] = 100 * (pad + result[axis] * (1 - 2 * pad)) + "%";
    }
  };
  node.onlostpointercapture = () => {
    node.classList.remove("drag");
    node.onpointermove = node.onlostpointercapture = node.onpointercancel = null;
    draggingLayer = null;
    $("snapx").hidden = $("snapy").hidden = true;
    if (result && token === opening && section === selectedSection()) savePlacement(result);
    else updatePlacement();
  };
  node.onpointercancel = () => {
    result = null;
  };
}

function keyPlacement(event) {
  if (draggingLayer || busy || playing || recording || placement.hidden) return;
  const arrows = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowDown: [0, 1], ArrowUp: [0, -1] };
  const direction = arrows[event.key];
  if (!direction && event.key !== "Escape") return;
  event.preventDefault();
  event.stopPropagation();
  if (!direction) {
    event.currentTarget.blur();
    selectPlacement(null);
    return;
  }
  const key = event.currentTarget.dataset.place;
  const scene = currentScene();
  const frame = fitLayer({ scene, key });
  const step = (event.shiftKey ? 10 : 1) / (1 - 2 * scene.canvasPadding);
  const dx = (step * direction[0]) / scene.canvasWidth;
  const dy = (step * direction[1]) / scene.canvasHeight;
  savePlacement(
    movedFrame({ key, frame, dx, dy, pixels: { width: 1, height: 1 }, handle: "", other: null, snap: false }),
  );
}

for (const key of frameKeys) {
  const node = document.createElement("div");
  node.tabIndex = 0;
  node.dataset.place = key;
  node.setAttribute("role", "group");
  node.setAttribute(
    "aria-label",
    names[key] + " frame. Drag to move, use the handles to resize, or nudge with arrow keys.",
  );
  node.innerHTML = handles.map((handle) => `<i data-grip="${handle}"></i>`).join("");
  node.onpointerdown = beginPlacement;
  node.ondblclick = (event) => {
    if (page() === "editor" && !event.target.dataset.grip) beginSourceCrop(key).catch(failure);
  };
  node.onfocus = () => selectPlacement(node);
  node.onkeydown = keyPlacement;
  placement.append(node);
}
document.addEventListener("pointerdown", (event) => {
  if (!placement.contains(event.target) && !$("inspector").contains(event.target)) selectPlacement(null);
});
