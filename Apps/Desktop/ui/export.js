"use strict";

const exportPreferences = () => ({
  preset: "custom",
  quality: "high",
  format: "mp4",
  audioQuality: "standard",
  ...edit.extras.exportRecipe,
});
const exportChoices = [
  { id: "fast", label: "Sharing" },
  { id: "balanced", label: "Recommended" },
  { id: "maximum", label: "Archive" },
  { id: "custom", label: "Custom" },
];
function automaticRate() {
  const fps = (playback.inputs.screen || playback.inputs.camera).fps;
  return [24, 30, 60].reduce(
    (best, value) => (Math.abs(fps - value) < Math.abs(fps - best) ? value : best),
    30,
  );
}
function customizeExport({
  preset = "custom",
  quality = exportPreferences().quality,
  height = config().exportHeight,
  fps = config().exportFps,
  targetMB = null,
  format = exportPreferences().format,
  audioQuality = exportPreferences().audioQuality,
}) {
  change(() => {
    edit.extras.exportRecipe = { preset, quality, format, audioQuality, changed: true };
    if (targetMB) edit.extras.exportRecipe.targetMB = targetMB;
    config().exportHeight = height;
    config().exportFps = fps;
  });
  return exportSheet();
}
function chooseExportPreset(preset) {
  const fps = automaticRate();
  if (preset === "fast")
    return customizeExport({
      preset,
      quality: "web",
      format: "mp4",
      audioQuality: "standard",
      height: 1080,
      fps: Math.min(fps, 30),
    });
  if (preset === "balanced") return customizeExport({ preset, quality: "high", height: 1080, fps });
  if (preset === "maximum") {
    const video = playback.inputs.screen || playback.inputs.camera;
    const edge = Math.min(video.width, video.height);
    return customizeExport({
      preset,
      quality: "high",
      height: [720, 1080, 1440, 2160].find((size) => size >= edge) || 2160,
      fps,
    });
  }
  return customizeExport({ preset });
}
async function setExportFile(options) {
  change(() => {
    edit.extras.exportRecipe = { ...exportPreferences(), ...options, preset: "custom", changed: true };
  });
  await exportSheet();
}
async function exportSheet() {
  if (audition) {
    await endAudition();
    refreshCleanup();
  }
  if (playing) await togglePlay();
  const recipe = config();
  const options = exportPreferences();
  const settings = await engine({
    command: "resolveDesktopScene",
    ...payload(),
    inputs: playback.inputs,
    exporting: true,
    editedDuration: map.editedDuration,
  });
  if (!playback || !edit || page() !== "editor") return;
  const hasAudio =
    (take.microphonePath && edit.extras.microphoneVolume) ||
    (take.systemAudioPath && edit.extras.systemAudioVolume) ||
    (edit.extras.music?.file && !edit.extras.music.muted && edit.extras.music.volume);
  const estimate =
    ((settings.videoBitrate + (hasAudio ? settings.audioBitrate : 0)) * map.editedDuration) / 8000000;
  modal(`<div class="stack exportOptions">
    <div class="line"><h1>Export video</h1><small>${precise(map.editedDuration)}</small></div>
    <div class="column"><strong class="ellipsis">${esc(recordingLabel(take.title))}</strong><small>${sourceInfo()}</small></div>
    <div class="field"><label for="profile">Preset</label>${picker({ id: "profile", label: "Export preset", value: options.preset, values: exportChoices })}</div>
    <div class="field"><span>Format</span>${segment({ key: "container", value: options.format, values: videoFormats })}</div>
    <div class="field"><label for="height">Resolution</label>${picker({
      id: "height",
      label: "Resolution",
      value: recipe.exportHeight,
      values: [0, 720, 1080, 1440, 2160].map((id) => ({
        id,
        label: id
          ? id === 2160
            ? "4K"
            : id + "p"
          : "Canvas · " + edit.scene.canvasWidth + " × " + edit.scene.canvasHeight,
      })),
    })}</div>
    <div class="field"><span>Export FPS</span>${segment({ key: "rate", value: recipe.exportFps, values: [24, 30, 60].map((id) => ({ id, label: id + " fps" })) })}</div>
    <div class="field"><span>Quality</span>${segment({
      key: "quality",
      value: options.targetMB ? "size" : options.quality,
      values: [
        { id: "web", label: "Web" },
        { id: "high", label: "High" },
        { id: "size", label: "File size" },
      ],
    })}</div>
    ${options.targetMB ? `<label class="line">Target size (MB)<input id="targetSize" type="number" min="0.1" max="100000" step="0.1" value="${options.targetMB}"></label>` : ""}
    ${hasAudio ? `<div class="field"><span>Audio quality</span>${segment({ key: "sound", value: options.audioQuality, values: audioQualities })}</div>` : ""}
    <div class="column exportSummary">
      <div class="line"><strong>${settings.canvasWidth} × ${settings.canvasHeight} · ${recipe.exportFps} fps</strong>
        <span>~${estimate.toFixed(1)} MB</span></div>
      <small>H.264 · ${(settings.videoBitrate / 1000000).toFixed(1)} Mbps · ${hasAudio ? "AAC " + settings.audioBitrate / 1000 + " kbps" : "Silent video"}</small>
      <p>Each export saves a new file in the recording folder.</p>
    </div></div>
    <div class="actions"><button data-close>Close</button><button id="saveVideo" class="accent big">${icon("export")}Export video</button></div>`);
  for (const [key, property] of [
    ["container", "format"],
    ["sound", "audioQuality"],
  ])
    all("#sheet [data-" + key + "]").forEach((button) => {
      button.onclick = () => setExportFile({ [property]: button.dataset[key] }).catch(failure);
    });
  $("profile").onchange = (event) => chooseExportPreset(event.target.value).catch(failure);
  $("height").onchange = (event) => customizeExport({ height: Number(event.target.value) }).catch(failure);
  all("[data-rate]").forEach(
    (button) => (button.onclick = () => customizeExport({ fps: Number(button.dataset.rate) }).catch(failure)),
  );
  all("[data-quality]").forEach(
    (button) =>
      (button.onclick = () => {
        const quality = button.dataset.quality;
        const settings =
          quality === "size" ? { targetMB: Math.max(0.1, Number(estimate.toFixed(1))) } : { quality };
        customizeExport(settings).catch(failure);
      }),
  );
  if ($("targetSize")) {
    const input = $("targetSize");
    input.onchange = () => {
      if (!input.reportValidity() || !input.value) return;
      customizeExport({ targetMB: input.valueAsNumber }).catch(failure);
    };
  }
  click({ id: "saveVideo", run: exportVideo });
}
function exportDescription(file) {
  return [
    file.format?.toUpperCase(),
    file.width && file.height ? file.width + " × " + file.height : "",
    file.framesPerSecond ? file.framesPerSecond + " fps" : "",
    file.quality ? (file.quality === "web" ? "Web" : "High") : "",
    (file.bytes / 1e6).toFixed(2) + " MB",
  ]
    .filter(Boolean)
    .join(" · ");
}

async function renderForAgent() {
  const root = init.outputRoot.replace(/[\\/]+$/, "");
  const directory = windowsHost ? root.replaceAll("/", "\\") + "\\take-agent" : root + "/take-agent";
  await openEditor({ directory });
  if (!playback || metadata.missingBackgrounds?.length || edit.extras.music?.missing)
    throw new Error("Open the editor and relink missing sources.");
  await document.fonts.ready;
  const { result } = await renderVideo({ forceMP4: true });
  if (folderName(result.outputPath) !== "export.mp4") throw new Error("Unexpected output file.");
  send({ nativeCommand: "agentRenderFinished", result: "ready" });
}
async function renderVideo({ forceMP4 }) {
  await saved;
  const voiceToken = await exportVoice();
  const ducking = await musicDucking(voiceToken);
  const graphics = await exportTitles();
  const settings = exportPreferences();
  if (forceMP4) settings.format = "mp4";
  const data = payload();
  data.extras = { ...data.extras, exportRecipe: settings };
  const result = await withCaptionImages((captionLayer) =>
    native({ cmd: "exportTake", ...data, voiceToken, musicDucking: ducking, graphics, captionLayer }),
  );
  return { result, settings };
}
async function exportVideo({ forSharing = false } = {}) {
  busy = true;
  modal(
    '<div class="stack"><div class="line"><h2>Exporting video…</h2><strong id="percent">0%</strong></div><progress id="progress" max="1"></progress></div>',
  );
  $("sheet").oncancel = (e) => e.preventDefault();
  try {
    const { result, settings } = await renderVideo({ forceMP4: forSharing });
    let detail = "";
    try {
      const record = await engine({
        command: "recordDesktopExport",
        ...project(),
        ...result,
        name: folderName(result.outputPath),
        settings,
      });
      detail = exportDescription({ ...record, bytes: record.fileSizeBytes });
    } catch (error) {
      detail = "Video saved. Couldn’t save export details. " + error.message;
    }
    modal(`<div class="stack"><h2>Video exported</h2><p>${esc(result.outputPath)}</p><small>${esc(detail)}</small></div>
      <div class="actions"><button data-close>Done</button><button id="shareExport">${icon("link")}${settings.format === "mp4" ? "Share" : "Share as MP4"}</button><button class="accent" id="revealExport">Show in folder</button></div>`);
    click({
      id: "shareExport",
      run: () => shareSheet({ file: settings.format === "mp4" ? result.outputPath : null }),
    });
    click({ id: "revealExport", run: () => revealFile(folderName(result.outputPath)) });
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
