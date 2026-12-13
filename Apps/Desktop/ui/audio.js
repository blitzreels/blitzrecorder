"use strict";

const audioKeys = { microphone: "Microphone", systemAudio: "System Audio" };

function highlightedAudio() {
  if (markIn == null || markOut == null || Math.abs(markIn - markOut) <= 0.035) return null;
  return { start: Math.min(markIn, markOut), end: Math.max(markIn, markOut) };
}

function withVolumeChange({ regions, change }) {
  const { start, end, source, volume } = change;
  const updated = [];
  for (const other of regions) {
    if (other.source !== source || other.start >= end || other.end <= start) {
      updated.push(other);
      continue;
    }
    if (other.start < start) updated.push({ ...other, end: start });
    if (other.end > end) updated.push({ ...other, start: end });
  }
  if (volume < 1) updated.push(change);
  return updated.sort((a, b) => a.start - b.start);
}

function setAudioRegion(region) {
  change(() => {
    edit.extras.audioRegions = withVolumeChange({ regions: edit.extras.audioRegions, change: region });
  });
  renderAudioRegions();
}

function regionLevel({ source, start, end }) {
  return (
    edit.extras.audioRegions.find(
      (part) => part.source === source && part.start <= start + 1 / 600 && part.end >= end - 1 / 600,
    )?.volume ?? 1
  );
}

function renderAudioRegions() {
  const panel = $("audioRegions");
  if (!panel || tab !== "audio" || page() !== "editor") return;
  const active = highlightedAudio();
  const available = Object.entries(audioKeys).filter(([key]) => take[key + "Path"]);
  const controls = active
    ? available
        .map(([key, source]) => {
          const value = regionLevel({ ...active, source });
          const label = value ? "Mute" : "Restore";
          return `<div class="gainRow">
      ${slider({ id: "rangeGain" + key, label: source, max: 100, unit: "%", value: Math.round(value * 100) })}
      <button id="muteRange${key}" title="${label} ${source.toLowerCase()} in this selection">${label}</button>
    </div>`;
        })
        .join("")
    : "<p>Drag across the timeline to mute or lower one part of a track.</p>";
  const regions = edit.extras.audioRegions;
  panel.innerHTML = `<div class="line"><h3>Selection volume</h3>
   ${active ? `<small>${precise(active.start)} – ${precise(active.end)}</small>` : ""}</div>${controls}
   ${
     regions.length
       ? `<div class="column audioList">${regions
           .map(
             (part, index) =>
               `<div class="line"><button class="quiet" data-audio-part="${index}">
       <span>${esc(part.source)} · ${part.volume ? Math.round(part.volume * 100) + "%" : "Muted"}</span>
       <small>${precise(part.start)} – ${precise(part.end)}</small></button>
       ${tool({ id: "clearPart" + index, glyph: "undo", label: "Restore volume" })}</div>`,
           )
           .join("")}</div>`
       : ""
   }`;
  if (active)
    for (const [key, source] of available) {
      const range = { ...active, source };
      $("rangeGain" + key).onchange = ({ target }) =>
        setAudioRegion({ ...range, volume: Number(target.value) / 100 });
      $("muteRange" + key).onclick = () => setAudioRegion({ ...range, volume: regionLevel(range) ? 0 : 1 });
    }
  for (const [index, part] of regions.entries()) {
    $("clearPart" + index).onclick = () => setAudioRegion({ ...part, volume: 1 });
  }
  for (const button of all("[data-audio-part]")) {
    button.onclick = () => {
      const part = regions[Number(button.dataset.audioPart)];
      setSelection(part);
      seek(part.start).catch(failure);
    };
  }
}

function audioMarkers() {
  return edit.extras.audioRegions
    .map((part) => {
      const top = part.source === audioKeys.microphone ? 0 : 50;
      return `<i class="regionVolume" style="top:${top}%;left:${(100 * part.start) / duration}%;width:${(100 * (part.end - part.start)) / duration}%;opacity:${1 - 0.6 * part.volume}">
      ${part.volume ? Math.round(part.volume * 100) + "%" : icon("muted")}</i>`;
    })
    .join("");
}
