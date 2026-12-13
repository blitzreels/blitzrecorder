"use strict";

function applyLayerEdit(values) {
  const selected = selectedSection();
  if ("cameraCropAmount" in values || "cameraCropPosition" in values) {
    const original = currentScene();
    const previous = cropValues({ scene: original, key: "secondCamera" });
    values = {
      secondCameraCropAmount: previous.amount,
      secondCameraCropPosition: previous.position,
      ...values,
    };
  }
  if (!selected) {
    for (const { layout } of edit.extras.segments) {
      for (const field of Object.keys(values)) {
        if (layout[field] == null && edit.scene[field] != null) layout[field] = copy(edit.scene[field]);
      }
    }
  }
  Object.assign(selected?.layout || edit.scene, values);
}

function cropValues({ scene, key }) {
  const prior = key === "secondCamera" && scene.secondCameraEnabled ? "camera" : key;
  const amount = scene[key + "CropAmount"] || scene[prior + "CropAmount"] || { x: 0, y: 0 };
  const position = scene[key + "CropPosition"] || scene[prior + "CropPosition"] || { x: 0, y: 0 };
  return { amount, position };
}

async function beginSourceCrop(key) {
  if (busy || recording || page() !== "editor" || document.querySelector("dialog[open]")) return;
  const token = opening;
  if (playing) await togglePlay();
  if (token !== opening || playing) return;
  const scene = currentScene();
  const media = layerMedia(key);
  if (!canPlace({ scene, key }) || !media?.width || !media?.height || activePause())
    throw Error("Choose a visible source to crop.");
  const frame = scene[key + "Frame"];
  const frameAspect =
    key === "camera" && scene.cameraShape === "circle"
      ? 1
      : (scene.canvasWidth * frame.width) / (scene.canvasHeight * frame.height);
  const base = baseCrop({ sourceAspect: media.width / media.height, frameAspect });
  let box = cropRect({ base, ...cropValues({ scene, key }) });
  const time = position,
    section = selectedSection();
  const modal = document.createElement("dialog");
  modal.id = "sourceCrop";
  modal.setAttribute("aria-label", "Crop " + names[key]);
  modal.innerHTML = `<div id="cropWell">
    <span id="cropLoading" role="status">Opening ${names[key]}…</span>
    <div id="rawSource" hidden>
      <img alt="" draggable="false">
      <div id="cropArea" tabindex="0" role="group" aria-label="Crop area. Drag to move or use the arrow keys to nudge.">
        <div class="cropGrid"></div>
        ${handles.map((handle) => `<i data-grip="${handle}"></i>`).join("")}
      </div>
    </div>
  </div>
  <div class="row cropBar">
    <b>${icon("crop")}Crop ${esc(names[key])}</b><small id="cropSize"></small>
    <button id="resetSourceCrop" class="quiet" disabled>Reset</button>
    <span class="grow"></span>
    <button id="cancelSourceCrop">Cancel</button>
    <button id="applySourceCrop" class="accent" disabled>Done</button>
  </div>`;
  document.body.append(modal);
  const area = $("cropArea"),
    picture = $("rawSource"),
    image = picture.querySelector("img");
  const done = $("applySourceCrop"),
    reset = $("resetSourceCrop"),
    well = $("cropWell");
  const paint = () => {
    paintLayer({ node: area, box, pad: 0 });
    $("cropSize").textContent =
      `${Math.round(box.width * media.width)} × ${Math.round(box.height * media.height)}`;
  };
  const measure = () => {
    const bounds = $("viewport").getBoundingClientRect();
    const small = bounds.width < 380 || bounds.height < 220;
    const rect = small ? { left: 0, top: 0, width: innerWidth, height: innerHeight } : bounds;
    for (const key of ["left", "top", "width", "height"]) modal.style[key] = rect[key] + "px";
    const scale = Math.min((well.clientWidth - 48) / media.width, (well.clientHeight - 48) / media.height);
    picture.style.width = media.width * scale + "px";
    picture.style.height = media.height * scale + "px";
  };
  const resize = new ResizeObserver(measure);
  const close = () => {
    resize.disconnect();
    image.onload = image.onerror = null;
    image.removeAttribute("src");
    modal.close();
    modal.remove();
  };
  modal.oncancel = (event) => {
    event.preventDefault();
    close();
  };
  $("cancelSourceCrop").onclick = close;
  reset.onclick = () => {
    box = cropRect({ base, amount: { x: 0, y: 0 }, position: { x: 0, y: 0 } });
    paint();
    area.focus();
  };
  done.onclick = () => {
    close();
    if (token !== opening || section !== selectedSection()) return;
    const { amount, position: offset } = cropControl({ base, box });
    change(() =>
      applyLayerEdit({
        [key + "CropAmount"]: amount,
        [key + "CropPosition"]: offset,
        [sourceKey(key) + "ContentMode"]: "fill",
      }),
    );
    inspector();
    updatePlacement();
  };
  modal.onkeydown = (event) => {
    if (event.key === "Enter" && !event.target.closest("button")) {
      event.preventDefault();
      done.click();
    }
  };
  area.onkeydown = (event) => {
    const unit = event.shiftKey ? 10 : 1;
    const dx = { ArrowLeft: -1, ArrowRight: 1 }[event.key] || 0;
    const dy = { ArrowUp: -1, ArrowDown: 1 }[event.key] || 0;
    if (!dx && !dy) return;
    event.preventDefault();
    box = dragCrop({ base, box, handle: "", dx: (dx * unit) / media.width, dy: (dy * unit) / media.height });
    paint();
  };
  area.onpointerdown = (event) => {
    if (event.button !== 0 || !event.isPrimary) return;
    event.preventDefault();
    area.focus();
    if (event.isTrusted) area.setPointerCapture(event.pointerId);
    const start = box,
      handle = event.target.dataset.grip || "";
    const bounds = picture.getBoundingClientRect();
    area.onpointermove = (move) => {
      if (move.pointerId !== event.pointerId) return;
      box = dragCrop({
        base,
        box: start,
        handle,
        dx: (move.clientX - event.clientX) / bounds.width,
        dy: (move.clientY - event.clientY) / bounds.height,
      });
      paint();
    };
    area.onpointercancel = () => {
      box = start;
      paint();
    };
    area.onpointerup = area.onlostpointercapture = () => {
      area.onpointermove = area.onpointercancel = area.onpointerup = area.onlostpointercapture = null;
      if (area.hasPointerCapture(event.pointerId)) area.releasePointerCapture(event.pointerId);
    };
  };
  modal.showModal();
  measure();
  resize.observe($("viewport"));
  try {
    const track = frameTrack(key);
    const end = Math.min(duration, media.durationSec || duration);
    const { image: src } = await native({
      cmd: "sourceFrame",
      ...project(),
      track,
      timeSec: Math.max(0, Math.min(time, end - 0.05)),
    });
    if (!modal.open) return;
    image.onload = () => {
      if (!modal.open) return;
      $("cropLoading").hidden = true;
      picture.hidden = false;
      done.disabled = reset.disabled = false;
      area.classList.add("chosen");
      paint();
      area.focus();
    };
    image.onerror = () => {
      close();
      failure(Error("Could not display this source frame."));
    };
    image.src = src;
  } catch (error) {
    if (!modal.open) return;
    close();
    throw error;
  }
}
