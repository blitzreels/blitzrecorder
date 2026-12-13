"use strict";

const portraitLayout = "Shorts 9:16";
const wideLayout = "YouTube 16:9";
const localFormatFields = [
  "pauseMessage",
  "cameraAngle",
  "secondCameraAngle",
  "backdrop",
  "backgroundAnimated",
  "segments",
  "textOverlays",
];

function cameraTiles({ layout, withScreen, screenAspect, cameraAspect }) {
  const portrait = layout === portraitLayout,
    landscape = layout === wideLayout;
  const aspect = portrait ? 9 / 16 : landscape ? 16 / 9 : 1;
  const gap = portrait ? 0 : 0.02 * aspect;
  const width = aspect - 2 * gap,
    height = 1 - 2 * gap;
  const fit = ({ width, height, ratio }) => {
    if (!ratio) return { width, height };
    const w = Math.min(width, height * ratio);
    return { width: w, height: w / ratio };
  };
  function group({ width, height, across, ratio }) {
    const size = fit({
      width: across ? (width - gap) / 2 : width,
      height: across ? height : (height - gap) / 2,
      ratio,
    });
    return { ...size, across, area: size.width * size.height };
  }
  let screen, camera, left, top;
  if (!withScreen) {
    const candidates = [true, false].map((across) =>
      group({ width, height, across, ratio: portrait ? 0 : cameraAspect }),
    );
    const trim = (tile) => Math.abs(Math.log(tile.width / tile.height / cameraAspect));
    camera = (
      portrait ? trim(candidates[1]) < trim(candidates[0]) : candidates[1].area > candidates[0].area + 0.0001
    )
      ? candidates[1]
      : candidates[0];
    left = (aspect - (camera.across ? 2 * camera.width + gap : camera.width)) / 2;
    top = (1 - (camera.across ? camera.height : 2 * camera.height + gap)) / 2;
  } else if (landscape) {
    const h = Math.min(
      height,
      Math.max(0.05, (width - gap + (gap * cameraAspect) / 2) / (screenAspect + cameraAspect / 2)),
    );
    const w = ((h - gap) * cameraAspect) / 2;
    const screenWidth = h * screenAspect;
    left = (aspect - screenWidth - gap - w) / 2;
    top = (1 - h) / 2;
    screen = { x: left / aspect, y: top, width: screenWidth / aspect, height: h };
    left += screenWidth + gap;
    camera = group({ width: w, height: h, across: false, ratio: 0 });
  } else {
    const size = fit({ width, height: height * (portrait ? 0.5 : 0.6), ratio: screenAspect });
    camera = group({
      width,
      height: height - size.height - gap,
      across: !portrait,
      ratio: portrait ? 0 : cameraAspect,
    });
    const camerasHeight = portrait ? 2 * camera.height + gap : camera.height;
    const y = (1 - size.height - gap - camerasHeight) / 2;
    screen = { x: (aspect - size.width) / (2 * aspect), y, width: size.width / aspect, height: size.height };
    left = (aspect - (portrait ? camera.width : 2 * camera.width + gap)) / 2;
    top = y + size.height + gap;
  }
  const normalized = ({ x, y, width, height }) => ({ x: Math.max(0, x), y: Math.max(0, y), width, height });
  const first = normalized({ x: left / aspect, y: top, width: camera.width / aspect, height: camera.height });
  const second = normalized({
    ...first,
    x: first.x + (camera.across ? (camera.width + gap) / aspect : 0),
    y: first.y + (camera.across ? 0 : camera.height + gap),
  });
  return {
    screenEnabled: withScreen,
    cameraEnabled: true,
    secondCameraEnabled: true,
    cameraShape: "rectangle",
    layerOrder: ["screen", "camera"],
    ...(screen ? { screenFrame: normalized(screen) } : {}),
    cameraFrame: first,
    secondCameraFrame: second,
  };
}

function outputFraming({ layout, source, ratios }) {
  const full = { x: 0, y: 0, width: 1, height: 1 };
  const common = {
    screenEnabled: source.screenEnabled,
    cameraEnabled: source.cameraEnabled,
    cameraShape: "rectangle",
    screenContentMode: "fit",
    secondCameraEnabled: false,
    secondCameraFrame: null,
    layerOrder: ["screen", "camera"],
  };
  if (source.cameraEnabled && source.secondCameraEnabled) {
    return { ...common, ...cameraTiles({ layout, withScreen: source.screenEnabled, ...ratios }) };
  }
  if (!source.cameraEnabled || !source.screenEnabled) {
    return { ...common, cameraFrame: { ...full }, screenFrame: { ...full } };
  }
  if (layout === portraitLayout)
    return {
      ...common,
      screenFrame: { ...full, height: 0.5 },
      cameraFrame: { ...full, y: 0.5, height: 0.5 },
    };
  const cameraWidth = layout === wideLayout ? 81 / 256 : 0.4;
  const camera = source.cameraFrame,
    screen = source.screenFrame;
  const right =
    screen?.height >= 0.999 && camera?.height >= 0.999 && camera.x >= screen.x + screen.width - 0.001;
  return {
    ...common,
    cameraFrame: { ...full, x: right ? 1 - cameraWidth : 0, width: cameraWidth },
    screenFrame: { ...full, x: right ? 0 : cameraWidth, width: 1 - cameraWidth },
  };
}

function rotatedFormat({ original, layout, size, ratios }) {
  const scene = { ...original.scene, ...size, ...outputFraming({ layout, source: original.scene, ratios }) };
  const segments = original.extras.segments.map((part) => ({
    ...part,
    layout: {
      ...part.layout,
      ...outputFraming({ layout, source: { ...original.scene, ...part.layout }, ratios }),
    },
  }));
  return { layout, scene, extras: { ...original.extras, segments } };
}

function formatsAfterSwitch({ state, from, to, size, ratios }) {
  const { renderSettings, ...scene } = state.scene;
  const local = {},
    shared = { ...state.extras };
  for (const key of localFormatFields) {
    if (key in shared) local[key] = shared[key];
    delete shared[key];
  }
  local.textOverlays ??= [];
  local.segments ??= [];
  const set = shared.outputFormats || { original: from, versions: [] };
  const versions = [
    { layout: from, scene, extras: local },
    ...set.versions.filter((version) => version.layout !== from),
  ];
  const original = versions.find((version) => version.layout === set.original);
  if (!original)
    throw Error("The original output format is missing. Reopen this recording before changing formats.");
  const version =
    versions.find((version) => version.layout === to) ||
    rotatedFormat({ original, layout: to, size, ratios });
  const next = JSON.parse(JSON.stringify(version));
  return {
    ...state,
    scene: { ...next.scene, renderSettings },
    extras: {
      ...shared,
      ...next.extras,
      outputFormats: { original: set.original, versions: versions.filter((item) => item.layout !== to) },
    },
  };
}

function outputRatios() {
  const ratio = (key) => {
    const media =
      page() === "capture"
        ? key === "screen" && capture.region
          ? capture.region
          : init.devices[key]?.find((item) => item.id === capture[key])
        : playback?.inputs[key];
    return media?.width > 0 && media?.height > 0 ? media.width / media.height : 16 / 9;
  };
  return { screenAspect: ratio("screen"), cameraAspect: ratio("camera") };
}

function selectOutput(layout) {
  const from = layoutName();
  if (layout === from || busy || recording) return;
  if (page() === "capture") return chooseScene({ id: sceneId(), layout }).catch(failure);
  if (page() !== "editor" || !playback) return;
  const original =
    edit.extras.outputFormats?.versions.find(
      (version) => version.layout === edit.extras.outputFormats.original,
    )?.scene || edit.scene;
  const edge = Math.min(original.canvasWidth, original.canvasHeight);
  try {
    const next = formatsAfterSwitch({
      state: edit,
      from,
      to: layout,
      size: canvasSize({ edge, layout }),
      ratios: outputRatios(),
    });
    clearRange();
    selectedMask = currentTitle = null;
    change(() => {
      edit = next;
    });
    editor();
  } catch (error) {
    failure(error);
    editor();
  }
}

if (typeof module !== "undefined") module.exports = { cameraTiles, outputFraming, formatsAfterSwitch };
