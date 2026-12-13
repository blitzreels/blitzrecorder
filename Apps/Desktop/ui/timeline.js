"use strict";

const sourceTracksHidden = () => prefs.collapsedTracks !== false;
const timelineHeightKey = () => (sourceTracksHidden() ? "compactTimelineHeight" : "timelineHeight");
let markIn = null,
  markOut = null,
  zoom = 1,
  activeScene = 0;
function clearRange() {
  pickedRanges = null;
  placedChoice = null;
  markIn = markOut = null;
  selectedTrack = "";
}
function showRange() {
  if (!$("range") || !railTime) return;
  const valid = markIn !== null && markOut !== null;
  const start = valid ? Math.min(markIn, markOut) : 0;
  const end = valid ? Math.max(markIn, markOut) : 0;
  const visible = railTime.output(end) - railTime.output(start);
  const extras = !valid && pickedRanges ? mergeSelection(pickedRanges.ranges) : [];
  const total = extras.reduce((sum, row) => sum + railTime.output(row.end) - railTime.output(row.start), 0);
  const hasRange = visible >= 1 / 600 - 1e-8;
  refreshSpokenSelection();
  highlightTextFrames();
  const prior = $("rangeSet");
  if (prior) prior.remove();
  if (extras.length) {
    const group = document.createElement("i");
    group.id = "rangeSet";
    group.innerHTML = extras.map((row) => `<i style="${railTime.style(row)}"></i>`).join("");
    $("range").before(group);
  }
  if ($("audioRegions")) renderAudioRegions();
  $("range").hidden = !hasRange;
  const placed = selectedPlaced();
  $("delete").disabled = !hasRange && !selectedTrack && !placed && total < 1 / 600 - 1e-8;
  for (const node of all('[data-placed][aria-pressed="true"]')) {
    if (node.dataset.id !== placed?.item.id) node.setAttribute("aria-pressed", "false");
  }
  if (placed)
    document
      .querySelector(`[data-placed="${placed.kind}"][data-id="${CSS.escape(placed.item.id)}"]`)
      ?.setAttribute("aria-pressed", "true");
  $("rangeStatus").textContent = extras.length
    ? `${extras.length} ranges · ${precise(total)} · Enter to delete · Esc to clear`
    : hasRange
      ? `Selected ${precise(railTime.output(start))} – ${precise(railTime.output(end))} · ${precise(visible)}`
      : placed
        ? `Selected ${itemNames[placed.kind]} · Drag to move or trim · S to split · Delete to remove`
        : selectedTrack
          ? "M or H to toggle selected track · Esc to clear"
          : markIn !== null && !valid
            ? `In ${precise(railTime.output(markIn))} · Press O to mark the end.`
            : markOut !== null && !valid
              ? `Out ${precise(railTime.output(markOut))} · Press I to mark the start.`
              : "Drag to select, edges stick to clips · Ctrl drag for a free range · Enter to delete";
  if (hasRange) {
    $("range").style.left = railTime.left(start);
    $("range").style.width = railTime.percent(visible);
  }
  for (const label of all("[data-track-label]"))
    label.classList.toggle("chosen", label.dataset.trackLabel === selectedTrack);
}
function cutRange({ a, b }) {
  if (a === null || b === null || Math.abs(a - b) < 1 / 600) return;
  trimClip({ start: Math.min(a, b), end: Math.max(a, b), restore: false });
}
function split() {
  const placed = selectedPlaced();
  if (placed) return splitPlaced(placed);
  if (
    !map.keptRanges.some((part) => position >= part.takeStart && position < part.takeEnd) ||
    position < 0.04 ||
    duration - position < 0.04 ||
    edit.extras.segments.some((s) => Math.abs(s.time - position) < 0.04)
  ) {
    return notify("Move the playhead inside a clip to split it.");
  }
  change(() => addPart({ time: position, layout: segmentLayout() }));
  if (tab === "layout") inspector();
  notify("Split at " + precise(position) + ". Layout changes apply to this segment.");
}
function updatePosition() {
  if (!edit || page() === "capture") return;
  if ($("play")) $("play").innerHTML = icon(playing ? "pause" : "play");
  if ($("clock") && railTime) $("clock").textContent = timecode(railTime.output(position));
  if ($("scrub") && document.activeElement !== $("scrub")) {
    $("scrub").value = position;
    $("scrub").style.setProperty("--pct", (100 * position) / duration + "%");
  }
  if ($("playhead") && railTime) {
    $("playhead").style.left = railTime.left(position);
    if (playing && zoom > 1) {
      const area = $("scroll");
      const x = $("playhead").getBoundingClientRect().left - area.getBoundingClientRect().left;
      const label = $("markers").offsetLeft;
      if (x > area.clientWidth - 18 || x < label) area.scrollLeft += x - label - 12;
    }
  }
  updateTitles();
  updateCaption();
  updateSpokenWord();
  const sceneIndex = edit.extras.segments.filter((section) => section.time <= position).length;
  if (sceneIndex !== activeScene && page() === "editor" && playback && tab === "layout") inspector();
  activeScene = sceneIndex;
  updatePlacement();
}
async function togglePlay() {
  clearLookPreview(true);
  if (!playback || page() === "capture" || busy) return;
  if (!playing && page() === "library" && edit.extras.microphoneVolume) {
    const openingTake = opening;
    await synchronizeVoice();
    if (openingTake !== opening) return;
  }
  if (!playing && position >= duration - 0.05) await seek(0);
  playing = (await native({ cmd: "playPause", ...project(), ...monitorOptions() })).playing;
  if (!playing && audition) {
    await endAudition();
    refreshCleanup();
  }
  updatePosition();
}
async function seek(seconds) {
  position = clamp({ value: seconds, max: duration });
  updatePosition();
  const requested = position;
  await native({ cmd: "seekTake", timeSec: requested, ...project() });
  if (!playing && Math.abs(requested - position) < 0.05) {
    position = requested;
    updatePosition();
  }
}
function drawWaveform() {
  if (!playback?.peaks.length || !$("wave")) return;
  paintWave({ canvas: $("wave"), peaks: playback.peaks });
}
function audioLevels() {
  const media = playback;
  if (media.analysis) return media.analysis;
  media.analysis = native({ cmd: "audioLevels", ...project() })
    .then((result) => {
      media.peaks = wavePeaks(result.rmsDb);
      if (playback === media) drawWaveform();
      return result;
    })
    .catch((error) => {
      media.analysis = null;
      throw error;
    });
  return media.analysis;
}
function timeline() {
  if (!playback || page() !== "editor") return;
  cancelPlacedDrag?.();
  const scroll = $("scroll")?.scrollLeft || 0;
  const top = $("scroll")?.scrollTop || 0;
  railTime = clipClock({ timing: map, showRemoved: originalTime && !!map.removedRanges.length });
  videoClips = railTime.clips(railSplits());
  const pitch = (railTime.length * 90) / Math.max(1, $("timeline").clientWidth * zoom - 254);
  const interval =
    [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400].find(
      (n) => n >= pitch,
    ) || 28800;
  const ticks = Array.from(
    { length: Math.ceil(railTime.length / interval - 0.00001) },
    (_, index) => index * interval,
  );
  const fraction = railTime.percent;
  function lane({ name, glyph, kind = "", body = "", short = false, track }) {
    return `<div class="track ${short ? "short" : ""}"><div class="row label" ${track ? `data-track-label="${track}"` : ""}>${icon(glyph)}${name}
      ${track ? trackControl({ key: track, name }) : ""}</div>
      <div class="strip ${kind}">${body}</div></div>`;
  }
  $("timeline").innerHTML = `<div id="resize"></div>${transport()}
    <div id="scroll"><div id="lanes" style="width:${zoom * 100}%">
    ${lane({
      name: `<button id="toggleTracks" class="quiet" aria-expanded="${!sourceTracksHidden()}">${icon(sourceTracksHidden() ? "arrow" : "down")}Source tracks</button>`,
      glyph: "library",
      short: true,
      body: ticks
        .map(
          (i) => `<span class="tick"
      style="left:${fraction(i)}">${interval < 1 ? precise(i) : timecode(i)}</span>`,
        )
        .join(""),
    })}
    ${lane({ name: "Video", glyph: "library", kind: "media composite", body: videoTiles("") })}
    ${lane({ name: "Transcript", glyph: "text", short: true, kind: "transcriptLane", body: transcriptLane() })}
    ${placedLanes(lane)}
    ${lane({
      name: "Zoom",
      glyph: "zoom",
      short: true,
      kind: "zoomLane",
      body: zoomMarkers(),
    })}
    ${sourceLanes(lane)}
    ${playback.hasAudio ? lane({ name: "Audio", glyph: "audio", kind: "audio", body: '<canvas id="wave" width="1000" height="44"></canvas>' + audioMarkers() }) : ""}
    ${edit.extras.music ? lane({ name: "Music", track: "music", glyph: "music", kind: "music" + (edit.extras.music.muted ? " muted" : ""), body: esc(edit.extras.music.title) + (edit.extras.music.missing ? " · Missing" : edit.extras.music.muted ? " · Muted" : " · " + Math.round(100 * edit.extras.music.volume) + "%") }) : ""}
    <div id="markers">${edit.extras.segments
      .filter((s) => railTime.visible(s.time))
      .map((s) => `<i class="splitAt" style="left:${railTime.left(s.time)}"></i>`)
      .join("")}
    ${map.removedRanges.map((c) => (railTime.showRemoved ? `<i class="cut" style="${railTime.style(c)}"></i>` : `<i class="splice" style="left:${railTime.left(c.start)}"></i>`)).join("")}
    ${cleanupMarkers()}<i id="range" hidden></i><i id="playhead"></i></div></div></div>
    <footer class="line"><span id="rangeStatus" class="ellipsis"></span><span class="row">${map.removedRanges.length ? `<button id="removedTime" class="quiet" title="Switch between original and edited time" aria-pressed="${railTime.showRemoved}">${railTime.showRemoved ? "Hide removed" : "Show removed"}</button>` : ""} ${videoClips.length} ${videoClips.length === 1 ? "clip" : "clips"}</span></footer>`;
  if ($("removedTime"))
    $("removedTime").onclick = () => {
      originalTime = !originalTime;
      timeline();
    };
  $("scroll").scrollLeft = scroll;
  $("scroll").scrollTop = top;
  $("undo").disabled = !historyBack.length;
  $("redo").disabled = !historyForward.length;
  if ($("wave")) {
    drawWaveform();
    if (!playback.peaks.length)
      audioLevels().catch((error) => {
        if ($("wave")) $("wave").title = error.message;
      });
  }
  bindSourceLanes();
  bindZoomMarkers();
  bindPlacedItems();
  bindTransport();
  click({
    id: "fit",
    run: () => {
      zoom = 1;
      timeline();
    },
  });
  $("zoom").onchange = (e) => {
    zoomTimeline(Number(e.target.value));
  };
  click({
    id: "toggleTracks",
    run: () => {
      selectedTrack = "";
      prefs.collapsedTracks = !sourceTracksHidden();
      storePrefs();
      updatePaneWidth();
      timeline();
    },
  });
  $("resize").ondblclick = () => {
    delete prefs[timelineHeightKey()];
    storePrefs();
    updatePaneWidth();
  };
  $("resize").onpointerdown = (e) => {
    const target = e.target;
    target.setPointerCapture(e.pointerId);
    target.onpointermove = (event) => {
      prefs[timelineHeightKey()] = clamp({
        value: innerHeight - event.clientY,
        min: 180,
        max: Math.min(600, innerHeight - 256),
      });
      updatePaneWidth();
    };
    target.onlostpointercapture = () => {
      target.onpointermove = null;
      storePrefs();
    };
  };
  populateTiles();
  bindRailSelection();
  bindSpeechStrip();
  showRange();
  updatePosition();
}
document.addEventListener("keydown", (event) => {
  if (
    document.querySelector("dialog[open]") ||
    ["INPUT", "SELECT", "TEXTAREA"].includes(event.target.tagName)
  )
    return;
  const key = event.key.toLowerCase(),
    mod = event.ctrlKey || event.metaKey;
  if (key === "escape" && busy && page() === "capture") {
    cancelCountdown = true;
    return;
  }
  if (busy) return;
  if (cancelTextDrag) {
    if (key === "escape") cancelTextDrag();
    event.preventDefault();
    return;
  }
  if (cancelPlacedDrag) {
    if (key === "escape") cancelPlacedDrag();
    event.preventDefault();
    return;
  }
  if ((key === "enter" || key === " ") && event.target.closest?.("[data-placed]")) return;
  if (maskShortcut(key)) {
    event.preventDefault();
    return;
  }
  if (key === "?" && !recording) {
    event.preventDefault();
    shortcuts();
    return;
  }
  if (mod && key === "," && !recording) {
    event.preventDefault();
    settings();
    return;
  }
  if (mod && key === "n" && !event.altKey) {
    event.preventDefault();
    newRecording();
    return;
  }
  if (mod && key === "2") {
    event.preventDefault();
    if (!recording) showShared().catch(failure);
    return;
  }
  if (mod && key === "1") {
    event.preventDefault();
    if (!recording) browseFolder("");
    return;
  }
  if (page() === "library" && libraryKey(event)) return;
  if (page() === "capture") {
    if (recording && mod && key === "m" && event.shiftKey) {
      event.preventDefault();
      markLiveMoment().catch(failure);
      return;
    }
    if (recording && mod && key === "n" && event.altKey) {
      event.preventDefault();
      toggleCallNotes().catch(failure);
      return;
    }
    if (mod && key === "l" && !recording) {
      event.preventDefault();
      $("live").click();
      return;
    }
    if (!mod && key === "a" && recording && $("switchAngle")) {
      event.preventDefault();
      $("switchAngle").click();
      return;
    }
    if (!mod && ["1", "2", "3", "4", "5"].includes(key)) {
      event.preventDefault();
      all("#scenes button")[Number(key) - 1]?.click();
      return;
    }
    if (key === "escape" && !recording) ($("back") || $("recordings")).click();
    if (mod && key === "r") {
      event.preventDefault();
      $(recording ? "stop" : "record").click();
    }
    return;
  }
  if (!playback) return;
  if (key === " ") {
    event.preventDefault();
    togglePlay().catch(failure);
    return;
  }
  if (key === "arrowleft" || key === "arrowright") {
    event.preventDefault();
    const direction = key === "arrowleft" ? -1 : 1;
    (event.shiftKey ? seekRelative(direction) : stepFrame(direction)).catch(failure);
    return;
  }
  if (page() !== "editor" || !railTime) return;
  if (mod && (key === "a" || key === "e")) {
    event.preventDefault();
    $(key === "a" ? "selectClip" : "export").click();
    return;
  }
  if (event.altKey) return;
  if (["=", "+", "-"].includes(key)) {
    event.preventDefault();
    zoomTimeline(zoom + (key === "-" ? -0.5 : 0.5));
    return;
  }
  if (mod && event.shiftKey && key === "f") {
    event.preventDefault();
    $("focus").click();
    return;
  }
  if (!mod && !event.shiftKey && ["m", "h"].includes(key)) {
    event.preventDefault();
    if (selectedTrack) toggleSource(selectedTrack);
    else if (key === "m") $("monitorMute").click();
    return;
  }
  if (!event.shiftKey && key === "b") {
    event.preventDefault();
    split();
    return;
  }
  if (!mod && event.shiftKey && ["delete", "backspace"].includes(key)) {
    event.preventDefault();
    restoreSelected();
    return;
  }
  if (!mod && !event.shiftKey) {
    const commands = {
      j: () => seekRelative(-3),
      k: () => playing && togglePlay(),
      l: playFaster,
      arrowup: () => jumpBoundary(-1),
      arrowdown: () => jumpBoundary(1),
      home: () => seek(railTime.source({ time: 0 })),
      end: () => seek(railTime.source({ time: railTime.length })),
      f: () => $("fit").click(),
    };
    if (Object.hasOwn(commands, key)) {
      event.preventDefault();
      Promise.resolve(commands[key]()).catch(failure);
      return;
    }
    if (/^[1-9]$/.test(key) && cameraChoices().length > 1) {
      event.preventDefault();
      cutCamera(Number(key)).catch(failure);
      return;
    }
  }
  if (mod && key === "z") {
    event.preventDefault();
    undo(event.shiftKey);
    return;
  }
  if (mod && key === "s") {
    event.preventDefault();
    saved.then(() => notify("Changes saved"));
    return;
  }
  if (!mod && event.shiftKey && key === "k" && has("screen")) {
    event.preventDefault();
    addZoomPoint().catch(failure);
    return;
  }
  if (
    !mod &&
    ["delete", "backspace"].includes(key) &&
    !selectedTrack &&
    !selectedPlaced() &&
    !pickedRanges &&
    markIn === null &&
    markOut === null &&
    tab === "motion" &&
    selectedZoomPoint >= 0 &&
    $("removePoint")
  ) {
    event.preventDefault();
    $("removePoint").click();
    return;
  }
  if (key === "escape") {
    if ($("closePoint")) $("closePoint").click();
    $("rangeMenu").open = false;
    clearRange();
    showRange();
    return;
  }
  const action = {
    enter: "delete",
    i: "start",
    o: "end",
    delete: "delete",
    backspace: "delete",
    x: "delete",
    s: "split",
  }[key];
  if (!mod && !event.shiftKey && typeof action === "string") {
    event.preventDefault();
    $(action).click();
  }
});
