"use strict";

let pickingArea = false;
function recordingAreaReady(image) {
  if (!pickingArea) return false;
  const frame = $("regionView");
  if (frame?.onload && !frame.hasAttribute("src")) frame.src = image;
  return true;
}
function chooseRecordingArea() {
  if (recording || pickingArea || !capture.screen) return;
  pickingArea = true;
  const screen = init.devices.screen.find((device) => device.id === capture.screen);
  const token = opening;
  clearTimeout(previewTimer);
  const sheet = $("sheet");
  modal(`<div class="stack">
    <div class="line"><h2>Recording area</h2><button id="wholeScreen" class="quiet">Use full source</button></div>
    <p id="areaHelp">Drag over the part you want to record, or enter its size below.</p>
    <div id="regionCanvas">
      <img alt="Selected screen or window" id="regionView" draggable="false">
      <div id="regionRect"></div>
    </div>
    <div class="line areaFields">${["X", "Y", "Width", "Height"].map((label) => `<label class="column grow">${label}<input type="number" step="2" id="area${label}" disabled></label>`).join("")}</div>
    </div><div class="actions"><button data-close>Cancel</button><button class="accent" id="useRegion" disabled>Use area</button></div>`);
  function finishArea() {
    if (!pickingArea) return;
    pickingArea = false;
    sheet.removeEventListener("close", onClose);
    sheet.removeEventListener("cancel", cancelArea);
    if (sheet.open) sheet.close();
    if (token === opening && page() === "capture") {
      $("frame").hidden = true;
      captureChrome();
      preview();
    }
  }
  function onClose() {
    if (!sheet.open) finishArea();
  }
  function cancelArea(event) {
    event.preventDefault();
    finishArea();
  }
  sheet.addEventListener("close", onClose);
  sheet.addEventListener("cancel", cancelArea);
  sheet.querySelector("[data-close]").onclick = finishArea;
  click({
    id: "wholeScreen",
    run: () => {
      delete capture.region;
      finishArea();
    },
  });
  const help = $("areaHelp");
  const frame = $("regionView");
  async function begin() {
    await native({ cmd: "stopPreview", keepSource: screen.id === "portal" });
    if (!pickingArea || token !== opening || !frame.isConnected) return;
    const display = screen.id === "portal" ? { ...screen, ...(await native({ cmd: "portalSize" })) } : screen;
    const { width: sourceWidth, height: sourceHeight } = display;
    if (!(sourceWidth >= 16 && sourceHeight >= 16))
      throw Error("Select an available screen or window first.");
    const scene = await preset({ id: "screen", layout: "YouTube 16:9" });
    if (!pickingArea || token !== opening || !frame.isConnected) return;
    const factor = Math.min(1, 1920 / Math.max(sourceWidth, sourceHeight));
    const even = (value) => Math.floor(value / 2) * 2;
    const w = even(sourceWidth),
      h = even(sourceHeight);
    Object.assign(scene, {
      canvasWidth: Math.max(16, even(sourceWidth * factor)),
      canvasHeight: Math.max(16, even(sourceHeight * factor)),
      screenFrame: { x: 0, y: 0, width: 1, height: 1 },
      canvasPadding: 0,
      screenCornerRadius: 0,
      screenShadowEnabled: false,
      screenEnabled: true,
      cameraEnabled: false,
      renderSettings: { ...defaults },
    });
    let region =
      capture.region &&
      capture.region.sourceWidth === sourceWidth &&
      capture.region.sourceHeight === sourceHeight
        ? { ...capture.region }
        : {
            x: even(w * 0.1),
            y: even(h * 0.1),
            width: even(w * 0.8),
            height: even(h * 0.8),
            sourceWidth,
            sourceHeight,
          };
    const surface = $("regionCanvas");
    const box = $("regionRect");
    surface.style.aspectRatio = sourceWidth + "/" + sourceHeight;
    surface.style.width = `min(100%, calc((100vh - 315px) * ${sourceWidth / sourceHeight}))`;
    const bounds = { x: w - 16, y: h - 16, width: w, height: h };
    const inputs = { x: $("areaX"), y: $("areaY"), width: $("areaWidth"), height: $("areaHeight") };
    const paint = () => {
      region.width = Math.min(w - region.x, Math.max(16, region.width));
      region.height = Math.min(h - region.y, Math.max(16, region.height));
      for (const [key, field] of Object.entries(inputs)) {
        field.value = region[key];
        field.max = bounds[key];
        field.min = key === "x" || key === "y" ? 0 : 16;
        field.disabled = false;
      }
      Object.assign(box.style, {
        left: (100 * region.x) / sourceWidth + "%",
        top: (100 * region.y) / sourceHeight + "%",
        width: (100 * region.width) / sourceWidth + "%",
        height: (100 * region.height) / sourceHeight + "%",
      });
    };
    for (const [key, field] of Object.entries(inputs)) {
      field.onchange = () => {
        if (field.value)
          region[key] = even(clamp({ value: Number(field.value), min: Number(field.min), max: bounds[key] }));
        paint();
      };
    }
    const coords = (event) => {
      const rect = surface.getBoundingClientRect();
      return {
        x: even(clamp({ value: (event.clientX - rect.left) / rect.width }) * sourceWidth),
        y: even(clamp({ value: (event.clientY - rect.top) / rect.height }) * sourceHeight),
      };
    };
    surface.onpointerdown = (event) => {
      if (event.button !== 0) return;
      const origin = coords(event);
      const old = { ...region };
      const move = event.target === box && !event.shiftKey;
      surface.setPointerCapture(event.pointerId);
      surface.onpointermove = (e) => {
        const pt = coords(e);
        if (move) {
          region.x = clamp({ value: old.x + pt.x - origin.x, max: w - old.width });
          region.y = clamp({ value: old.y + pt.y - origin.y, max: h - old.height });
        } else {
          region.x = Math.min(origin.x, pt.x, w - 16);
          region.y = Math.min(origin.y, pt.y, h - 16);
          region.width = Math.abs(pt.x - origin.x);
          region.height = Math.abs(pt.y - origin.y);
        }
        paint();
      };
      surface.onlostpointercapture = () => {
        surface.onpointermove = null;
      };
    };
    paint();
    frame.onload = () => {
      if (pickingArea && frame.isConnected && sheet.open && $("useRegion")) {
        $("useRegion").disabled = false;
        native({ cmd: "stopPreview", keepSource: screen.id === "portal" }).catch(failure);
      }
    };
    click({
      id: "useRegion",
      run: () => {
        if (region.width === w && region.height === h) delete capture.region;
        else capture.region = region;
        finishArea();
      },
    });
    await native({
      cmd: "startPreview",
      camera: "",
      screen: capture.screen,
      display,
      scene,
      fps: 24,
      extras: copy(baseExtras),
    });
  }
  begin().catch((error) => {
    if (help.isConnected) help.textContent = error.message;
  });
}
