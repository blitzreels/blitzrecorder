"use strict";

async function exportSheet() {
  if (!playback || !take || busy) return;
  if (page() === "library") await openEditor(take);
  if (!playback || page() !== "editor") return;
  if (audition) {
    await endAudition();
    refreshCleanup();
  }
  if (playing) await togglePlay();
  exportPage.additional.clear();
  exportPage.folder = null;
  await refreshExport();
}
async function refreshExport() {
  const revision = ++exportPage.revision;
  const token = opening;
  const settings = exportPreferences();
  const hasAudio = !!(
    (take.microphonePath && edit.extras.microphoneVolume) ||
    (take.systemAudioPath && edit.extras.systemAudioVolume) ||
    (edit.extras.music?.file && !edit.extras.music.muted && edit.extras.music.volume)
  );
  const current = selectedOutputs().map(({ state }) => exportProfile({ scene: state.scene, settings }));
  const tiles = ["compact", "high", "maximum"].map((quality) => {
    const scene =
      quality === "maximum"
        ? { ...edit.scene, renderSettings: { exportHeight: 0, exportFps: exportSourceRate() } }
        : edit.scene;
    return exportProfile({
      scene,
      settings: { quality, playbackRate: settings.playbackRate, audioQuality: settings.audioQuality },
    });
  });
  const { profiles } = await engine({
    command: "desktopExportEstimates",
    choices: [...current, ...tiles],
    duration: map.editedDuration,
    hasAudio,
  });
  if (revision !== exportPage.revision || opening !== token || busy || page() !== "editor" || !playback)
    return;
  const profile = profiles[0],
    count = current.length,
    batch = count > 1;
  const bytes = profiles.slice(0, count).reduce((sum, item) => sum + item.bytes, 0);
  const title = batch ? count + " videos" : outputName(layoutName());
  const summary =
    title +
    " · " +
    exportResolution(Math.min(profile.width, profile.height)) +
    " · " +
    config().exportFps +
    " fps";
  const advanced = $("exportAdvanced")?.open;
  const history = $("exportHistory")?.open;
  const scroll = $("outputBody")?.scrollTop || 0;
  const active = $("sheet").contains(document.activeElement) ? document.activeElement.id : null;
  const folder = exportPage.folder || take.directory;
  modal(`<div class="outputPanel exportOptions ${metadata.exports.length ? "withHistory" : ""}">
    ${outputsHeader({ destination: "file", summary })}
    <div id="outputBody" class="column">
      ${qualityButtons({ profile, tiles: profiles.slice(count), settings })}
      ${advancedOutput({ profile, settings, hasAudio, batch })}
      ${exportHistory()}
    </div>
    <div class="column outputAction"><div class="row">${icon("folder")}
      <span class="ellipsis grow" title="${esc(folder)}">${esc(folderName(folder))}</span>
      ${exportPage.folder ? '<button class="bare" id="defaultExportFolder">Reset</button>' : ""}
      <button id="changeExportFolder" class="quiet" aria-label="Change export folder">Change…</button></div>
      <button id="saveVideo" class="accent big">${icon("export")}Export ${batch ? title : "video"} · ≈ ${fileSize(bytes)}</button>
    </div></div>`);
  $("exportAdvanced").open = !!advanced;
  if ($("exportHistory")) $("exportHistory").open = !!history;
  $("outputBody").scrollTop = scroll;
  if (active && $(active)) $(active).focus({ preventScroll: true });
  bindOutputControls();
}
function exportDescription(file) {
  return [
    file.format?.toUpperCase(),
    file.width && file.height ? file.width + " × " + file.height : "",
    file.framesPerSecond ? file.framesPerSecond + " fps" : "",
    exportQualities[file.quality]?.name,
    file.playbackRate > 1 ? file.playbackRate + "×" : "",
    fileSize(file.bytes),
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
  const { result } = await renderVideo({ forceMP4: true, state: edit });
  if (folderName(result.outputPath) !== "export.mp4") throw new Error("Unexpected output file.");
  send({ nativeCommand: "agentRenderFinished", result: "ready" });
}
async function renderVideo({ forceMP4, state }) {
  await saved;
  const voiceToken = await exportVoice();
  const ducking = await musicDucking(voiceToken);
  const graphics = await exportTitles(state);
  const settings = exportPreferences();
  if (forceMP4) {
    settings.format = "mp4";
    if (["proRes", "compact"].includes(settings.quality)) {
      settings.quality = "high";
      delete settings.targetMB;
    }
  }
  const data = {
    ...project(),
    ...state,
    zoomEvents: zoomEvents(),
    extras: { ...state.extras, exportRecipe: settings },
  };
  const result = await withCaptionImages({
    state,
    render: (captionLayer) =>
      native({ cmd: "exportTake", ...data, voiceToken, musicDucking: ducking, graphics, captionLayer }),
  });
  return { result, settings };
}
async function saveExportDetails({ result, settings }) {
  const name = folderName(result.outputPath);
  try {
    const record = await engine({
      command: "recordDesktopExport",
      renderedRevision: metadata.editRevision,
      ...project(),
      ...result,
      name,
      settings,
    });
    const file = { ...record, bytes: record.fileSizeBytes, created: Date.parse(record.createdAt) / 1000 };
    metadata.exports = [file, ...metadata.exports.filter((old) => old.name !== name)];
    return exportDescription(file);
  } catch (error) {
    return "Video saved. Couldn’t save export details. " + error.message;
  }
}
function exportComplete({ completed, folder }) {
  const single = completed.length === 1;
  const { settings, result } = completed[0];
  const shareReady = settings.format === "mp4" && !["proRes", "compact"].includes(settings.quality);
  const showFile = (item) =>
    native({ cmd: "revealInExplorer", path: folder || take.directory, file: folderName(item.path) });
  modal(`<div class="stack"><h2>${single ? "Video exported" : completed.length + " videos exported"}</h2>
    ${completed
      .map(
        (item, i) => `<div class="column completedExport">
      <div class="line"><strong>${outputName(item.layout)}</strong>${single ? "" : `<button data-locate-output="${i}" class="icon" aria-label="Show ${outputName(item.layout)} in folder">${icon("folder")}</button>`}</div>
      <p>${esc(item.path)}</p><small>${esc(item.detail)}</small></div>`,
      )
      .join("")}</div>
    <div class="actions"><button data-close>Done</button>
    <button id="shareExport">${icon("link")}${shareReady ? (single ? "Share" : "Share " + outputName(completed[0].layout)) : "Share as MP4"}</button>
    <button class="accent" id="revealExport">Show in folder</button></div>`);
  click({ id: "shareExport", run: () => shareSheet({ file: shareReady ? result.outputPath : null }) });
  click({ id: "revealExport", run: () => showFile(completed[0]) });
  all("[data-locate-output]").forEach(
    (button) => (button.onclick = () => showFile(completed[button.dataset.locateOutput]).catch(failure)),
  );
}
async function exportVideo({
  forSharing = false,
  outputs = [{ state: edit, layout: layoutName() }],
  folder = null,
} = {}) {
  if (busy) return;
  busy = true;
  const completed = [];
  modal(
    '<div class="stack"><div class="line"><h2 id="exportStatus">Exporting video…</h2><strong id="percent">0%</strong></div><progress id="progress" max="1"></progress></div>',
  );
  $("sheet").oncancel = (e) => e.preventDefault();
  try {
    for (const { state, layout } of outputs) {
      if (outputs.length > 1) {
        $("exportStatus").textContent =
          `Exporting ${outputName(layout)} · ${completed.length + 1} of ${outputs.length}`;
        $("percent").textContent = "0%";
        $("progress").value = 0;
      }
      const { result, settings } = await renderVideo({ forceMP4: forSharing, state });
      const detail = await saveExportDetails({ result, settings });
      const item = { result, settings, detail, layout, path: result.outputPath };
      completed.push(item);
      if (folder && pathKey(folder) !== pathKey(take.directory)) {
        const response = await native({ cmd: "copyExport", folder, layout: outputName(layout) });
        item.path = response.path;
      }
    }
    exportComplete({ completed, folder });
    return completed[0].result;
  } catch (error) {
    const savedPaths = completed.map((item) => item.path).join("\n");
    modal(`<div class="stack"><h2>${completed.length ? "Export interrupted" : "Export failed"}</h2><p>${esc(error.message)}</p>
      ${savedPaths ? `<strong>Already saved</strong><p>${esc(savedPaths)}</p>` : ""}</div>
      <div class="actions"><button data-close>Close</button><button id="retry">Retry</button></div>`);
    click({ id: "retry", run: refreshExport });
  } finally {
    busy = false;
    $("sheet").oncancel = null;
  }
}
