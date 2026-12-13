"use strict";

const exportPreferences = () => ({
  preset: "custom",
  quality: "high",
  format: "mp4",
  audioQuality: "standard",
  playbackRate: 1,
  ...edit.extras.exportRecipe,
});
const exportQualities = {
  compact: { name: "Compact", hint: "For messages and email" },
  web: { name: "Web", hint: "Web · H.264 for fast uploads" },
  high: { name: "High", hint: "Sharpest upload for TikTok, Reels and YouTube" },
  maximum: { name: "Original", hint: "Source resolution and frame rate, re-encoded at high quality." },
  proRes: { name: "ProRes", hint: "ProRes master for editing · very large MOV file" },
};
const outputName = (layout) =>
  layout === portraitLayout ? "Vertical" : layout === wideLayout ? "Landscape" : "Square";
const exportResolution = (height) => (height === 2160 ? "4K" : height + "p");
const exportSourceRate = () => {
  const fps = (playback.inputs.screen || playback.inputs.camera).fps;
  return [24, 30, 60].reduce(
    (best, value) => (Math.abs(fps - value) < Math.abs(fps - best) ? value : best),
    30,
  );
};
const exportPage = { folder: null, additional: new Set(), revision: 0 };
function customizeExport({
  preset = "custom",
  quality = exportPreferences().quality,
  height = config().exportHeight,
  fps = config().exportFps,
  targetMB = null,
  format = exportPreferences().format,
  audioQuality = exportPreferences().audioQuality,
  playbackRate = exportPreferences().playbackRate,
}) {
  change(() => {
    if (quality === "maximum" && preset !== "maximum") quality = "high";
    if (quality === "proRes") format = "mov";
    edit.extras.exportRecipe = { preset, quality, format, audioQuality, playbackRate, changed: true };
    if (targetMB && quality !== "proRes") edit.extras.exportRecipe.targetMB = targetMB;
    config().exportHeight = height;
    config().exportFps = fps;
  });
  return refreshExport();
}
function chooseQuality(quality) {
  return quality === "maximum"
    ? customizeExport({ quality, preset: "maximum", height: 0, fps: exportSourceRate() })
    : customizeExport({ quality });
}
function exportProfile({ scene, settings }) {
  return { ...exportDimensions(scene), fps: scene.renderSettings.exportFps, settings };
}
function selectedOutputs() {
  const from = layoutName();
  return [from, ...exportPage.additional].map((to) => ({
    layout: to,
    state: formatForOutput({ state: edit, from, to }),
  }));
}
function outputsHeader({ destination, summary }) {
  return `<div class="column outputsHeader"><div class="line"><div class="column">
    <h1>${destination === "reels" ? "Send to BlitzReels" : "Export"}</h1><span>${esc(summary)}</span></div>
    <button class="bare icon" data-close title="Close export" aria-label="Close export">${icon("close")}</button></div>
    ${segment({
      key: "destination",
      value: destination,
      values: [
        { id: "file", label: "Save to computer", icon: "folder" },
        { id: "link", label: "Share link", icon: "link" },
        { id: "reels", label: "BlitzReels", icon: "send" },
      ],
    })}</div>`;
}
function bindDestinations() {
  all("#sheet [data-destination]").forEach((button) => {
    button.onclick = () => {
      if (button.classList.contains("active")) return;
      const destination = button.dataset.destination;
      (destination === "reels" ? showReels() : destination === "link" ? shareSheet() : exportSheet()).catch(
        failure,
      );
    };
  });
}
function qualityButtons({ profile, tiles, settings }) {
  const active = settings.quality;
  const hint = settings.targetMB
    ? `Custom size, encoded like ${exportQualities[active].name}. Pick a quality to undo.`
    : exportQualities[active].hint;
  const quality = ["compact", "high", "maximum"]
    .map(
      (
        id,
        i,
      ) => `<button data-hero="${id}" aria-pressed="${active === id && !settings.targetMB}" class="column">
    <strong>${exportQualities[id].name}</strong><small>${fileSize(tiles[i].bytes)}</small></button>`,
    )
    .join("");
  const edge = Math.min(profile.width, profile.height);
  const sizes = [720, 1080, 1440, 2160];
  if (!sizes.includes(edge)) sizes.unshift(edge);
  const resolution = segment({
    key: "resolution",
    value: edge,
    values: sizes.map((id) => ({ id, label: exportResolution(id) })),
  });
  return `<div class="field"><span>Quality</span><div class="qualityButtons">${quality}</div><small>${esc(hint)}</small></div>
     <div class="field"><span>Resolution</span>${resolution}</div>`;
}
function fileSizeControls({ profile, hasAudio, settings, batch }) {
  if (settings.quality === "proRes") return "";
  const fixed = hasAudio ? profile.audioBitrate : 0;
  const min = Math.max(0.1, Math.ceil(((400000 + fixed) * profile.duration) / 788000) / 10);
  const max = Math.min(
    100000,
    Math.max(min + 0.1, Math.floor(((80000000 + fixed) * profile.duration) / 788000) / 10),
  );
  if (max <= min) return "";
  const value = Math.min(max, Math.max(min, Number((settings.targetMB || profile.bytes / 1e6).toFixed(1))));
  const pct = (100 * (value - min)) / (max - min);
  return `<div class="column"><div class="line"><label for="targetSize">File size${batch ? " per video" : ""}</label>
    <div class="row">${settings.targetMB ? '<button id="resetSize" class="bare">Reset</button>' : ""}
    <input id="targetSize" type="number" step=".1" value="${value}" min="${min}" max="${max}">MB</div></div>
    <input type="range" aria-label="Target file size in MB" id="sizeSlider" min="${min}" max="${max}" step=".1" value="${value}" style="--pct:${pct}%"></div>`;
}
function advancedOutput({ profile, settings, hasAudio, batch }) {
  const pro = settings.quality === "proRes";
  const values = ["compact", "web", "high", "proRes"].map((id) => ({
    id,
    label: id === "compact" ? "Small" : id === "proRes" ? "Master" : exportQualities[id].name,
  }));
  const row = ({ title, key, value, values }) =>
    `<div class="field"><span>${title}</span>${segment({ key, value, values })}</div>`;
  const formats = layouts
    .filter((item) => item.id !== layoutName())
    .map(
      (item) =>
        `<label class="row"><input type="checkbox" data-extra-output="${item.id}" ${exportPage.additional.has(item.id) ? "checked" : ""}>${outputName(item.id)}</label>`,
    )
    .join("");
  const codec = { hevc: "HEVC", h264: "H.264", prores: "ProRes 422" }[profile.videoCodec];
  return `<details id="exportAdvanced"><summary>${icon("down")}Advanced settings<small>${profile.outputFormat.toUpperCase()} · ${config().exportFps} fps${batch ? " · +" + exportPage.additional.size : ""}</small></summary>
    <div class="column exportAdvanced">
    ${fileSizeControls({ profile, settings, hasAudio, batch })}
    ${row({ title: "Encoding profile", key: "quality", value: settings.quality === "maximum" ? "high" : settings.quality, values })}
    ${slider({ id: "exportSpeed", label: "Speed", min: 1, max: 2, step: 0.1, value: profile.playbackRate, unit: "×" })}
    ${row({ title: "Frame rate", key: "rate", value: config().exportFps, values: [24, 30, 60].map((id) => ({ id, label: id + " fps" })) })}
    ${row({ title: "File format", key: "container", value: profile.outputFormat, values: pro ? videoFormats.filter((o) => o.id === "mov") : videoFormats })}
    ${hasAudio && !pro && settings.quality !== "compact" ? row({ title: "Audio quality", key: "sound", value: settings.audioQuality, values: audioQualities }) : ""}
    <div class="field"><span>Also export</span><div class="row otherFormats">${formats}</div></div>
    <small>≈ ${fileSize(profile.bytes)} · ${codec} · ${(profile.videoBitrate / 1e6).toFixed(1)} Mbps · ${hasAudio ? "AAC " + profile.audioBitrate / 1000 + " kbps" : "Silent video"} · ${precise(profile.duration)}</small>
    </div></details>`;
}
function exportHistory() {
  const files = metadata.exports || [];
  if (!files.length) return "";
  return `<details id="exportHistory"><summary>${icon("down")}Previous exports<small>${files.length}</small></summary>
    ${files
      .map(
        (file, i) => `<div class="line outputItem"><div class="column">
      <strong class="ellipsis">${esc(file.name)}</strong><small>${esc(exportDescription(file))}</small></div>
      ${file.quality && file.width && file.height ? `<button class="quiet" data-reuse-output="${i}">Use settings</button>` : ""}
      ${file.format === "mp4" && (!file.videoCodec || file.videoCodec === "h264") ? `<button class="icon" data-share-output="${i}" aria-label="Share ${esc(file.name)}" title="Share link">${icon("link")}</button>` : ""}
      <button class="icon" data-find-output="${i}" aria-label="Show ${esc(file.name)} in folder" title="Show in folder">${icon("folder")}</button></div>`,
      )
      .join("")}</details>`;
}
function bindOutputControls() {
  const setFile = (patch) => customizeExport({ ...exportPreferences(), ...patch }).catch(failure);
  for (const [key, run] of Object.entries({
    hero: chooseQuality,
    quality: chooseQuality,
    rate: (value) => customizeExport({ fps: Number(value) }),
    resolution: (value) =>
      customizeExport({
        height:
          Number(value) === Math.min(edit.scene.canvasWidth, edit.scene.canvasHeight) ? 0 : Number(value),
      }),
    container: (format) => setFile({ format }),
    sound: (audioQuality) => setFile({ audioQuality }),
  }))
    all("#sheet [data-" + key + "]").forEach(
      (button) => (button.onclick = () => Promise.resolve(run(button.dataset[key])).catch(failure)),
    );
  $("exportSpeed").onchange = (e) => setFile({ playbackRate: e.target.valueAsNumber });
  if ($("targetSize")) {
    const input = $("targetSize");
    $("sizeSlider").oninput = (e) => (input.value = e.target.value);
    $("sizeSlider").onchange = input.onchange = () => {
      if (input.value && input.reportValidity()) setFile({ targetMB: input.valueAsNumber });
    };
    if ($("resetSize")) $("resetSize").onclick = () => setFile({ targetMB: null });
  }
  all("#sheet [data-extra-output]").forEach(
    (input) =>
      (input.onchange = () => {
        const field = input.dataset.extraOutput;
        if (input.checked) exportPage.additional.add(field);
        else exportPage.additional.delete(field);
        refreshExport().catch(failure);
      }),
  );
  $("changeExportFolder").onclick = async () => {
    try {
      const result = await native({ cmd: "chooseExportFolder" });
      if (result.folder) {
        exportPage.folder = result.folder;
        await refreshExport();
      }
    } catch (error) {
      failure(error);
    }
  };
  if ($("defaultExportFolder"))
    click({
      id: "defaultExportFolder",
      run: () => {
        exportPage.folder = null;
        return refreshExport();
      },
    });
  all("#sheet [data-find-output]").forEach(
    (button) =>
      (button.onclick = () => revealFile(metadata.exports[button.dataset.findOutput].name).catch(failure)),
  );
  all("#sheet [data-share-output]").forEach(
    (button) =>
      (button.onclick = () =>
        shareSheet({ file: metadata.exports[button.dataset.shareOutput].name }).catch(failure)),
  );
  all("#sheet [data-reuse-output]").forEach(
    (button) =>
      (button.onclick = () => {
        const file = metadata.exports[button.dataset.reuseOutput];
        const height = Math.min(file.height, file.width);
        customizeExport({
          height: height === Math.min(edit.scene.canvasWidth, edit.scene.canvasHeight) ? 0 : height,
          quality: file.quality,
          format: file.format,
          fps: file.framesPerSecond,
          playbackRate: file.playbackRate || 1,
          audioQuality: file.audioQuality || "standard",
          preset: file.preset || "custom",
          targetMB: file.targetFileSize / 1e6 || null,
        }).catch(failure);
      }),
  );
  bindDestinations();
  click({
    id: "saveVideo",
    run: () => exportVideo({ outputs: selectedOutputs(), folder: exportPage.folder }),
  });
}
