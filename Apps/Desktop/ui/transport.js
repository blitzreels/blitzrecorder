"use strict";

const speeds = [0.5, 0.75, 1, 1.25, 1.5, 2, 2.5];
const monitorOptions = () => ({
  speed: speeds.includes(prefs.playbackSpeed) ? prefs.playbackSpeed : 1,
  monitor: clamp({ value: prefs.monitorVolume ?? 1 }),
});
function rangeMenu() {
  return `<details id="rangeMenu">
    <summary aria-label="Select range" title="Select range">${icon("range")}${icon("down")}</summary>
    <div class="column">
      <button id="start">Mark in <kbd>I</kbd></button>
      <button id="end">Mark out <kbd>O</kbd></button>
      <button id="selectClip">Select clip <kbd>Ctrl A</kbd></button>
      <button id="before">Select before playhead</button>
      <button id="after">Select after playhead</button>
      ${map.removedRanges.length ? '<button id="restoreSelection">Restore footage <kbd>Shift Delete</kbd></button>' : ""}
      <button id="clearSelection">Clear range <kbd>Esc</kbd></button>
    </div></details>`;
}
function transport() {
  const { speed, monitor } = monitorOptions();
  return `<div class="bar" id="transport">
    <div class="row"><button id="split" aria-label="Split" title="Split at playhead (S)">${icon("edit")}</button>
      <button id="delete" aria-label="Delete" title="Cut selected range (Delete)">${icon("trash")}</button>
      ${rangeMenu()}</div>
    <div class="row">
      <div class="row shuttle">${tool({ id: "prev", glyph: "prev", label: "Previous frame" })}
      <button id="play" aria-label="Play or pause"></button>${tool({ id: "next", glyph: "next", label: "Next frame" })}</div>
      <strong id="clock"></strong><small title="${railTime.showRemoved ? "Source" : "Edited"} duration">/ ${timecode(railTime.length)}</small>
      ${picker({ id: "speed", label: "Playback speed", values: speeds.map((id) => ({ id, label: id + "×" })), value: speed })}
    </div>
    <div class="row adjustments">
      <div class="row volume">
        ${tool({ id: "monitorMute", glyph: monitor ? "audio" : "muted", label: monitor ? "Mute preview" : "Unmute preview" })}
        <input type="range" min="0" max="100" step="1" value="${Math.round(monitor * 100)}" id="monitor"
          style="--pct:${monitor * 100}%" aria-label="Preview volume">
        <small id="level">${Math.round(monitor * 100)}%</small>
      </div>
      <label class="row zoom">${icon("zoomOut")}<input type="range" min="1" max="8" step=".25" id="zoom"
        value="${zoom}" style="--pct:${((zoom - 1) / 7) * 100}%" aria-label="Timeline zoom">${icon("zoom")}</label>
      <button id="fit" title="Fit full timeline" aria-label="Fit full timeline">${icon("fit")}</button>
      ${tool({ id: "shortcuts", glyph: "keys", label: "Keyboard shortcuts (?)" })}
    </div></div>`;
}
function shortcuts() {
  const keys = [
    ["New recording", "Ctrl N"],
    ["Recordings", "Ctrl 1"],
    ["Shared", "Ctrl 2"],
    ["Record or stop in capture", "Ctrl R"],
    ...(init.canStopGlobally ? [["Stop from any window", init.desktopKeys?.stop || "Ctrl Shift R"]] : []),
    ...(init.floatingControls || init.desktopKeys?.controls
      ? [["Show or hide recording controls", init.desktopKeys?.controls || "Ctrl Alt H"]]
      : []),
    ["Play or pause", "Space"],
    ["Step one frame", "← / →"],
    ["Back 3 seconds · pause · play faster", "J / K / L"],
    ["Jump one second", "Shift ← / →"],
    ["Previous or next boundary", "↑ / ↓"],
    ["Start or end of recording", "Home / End"],
    ["Mark in or out", "I / O"],
    ["Select clip", "Ctrl A"],
    ["Split at playhead", "Ctrl B or S"],
    ["Cut to a camera at the playhead", "1 – 9"],
    ["Add zoom point", "Shift K"],
    ["Extend word or clip selection", "Shift click"],
    ["Add or remove a word or clip", "Ctrl click"],
    ["Delete selected ranges", "Enter / Delete"],
    ["Restore removed footage", "Shift Delete"],
    ["Trim or restore a clip", "Drag either edge"],
    ["Snap range to clips", "Drag a track"],
    ["Select a free range", "Ctrl drag"],
    ["Clear range", "Esc"],
    ["Toggle selected track", "M or H"],
    ["Mute preview without a selection", "M"],
    ["Zoom timeline", "Ctrl − / +"],
    ["Fit recording", "F"],
    ["Toggle Focus", "Ctrl Shift F"],
    ["Undo or redo", "Ctrl Z / Ctrl Shift Z"],
    ["Save", "Ctrl S"],
    ["Export", "Ctrl E"],
    ["Keyboard shortcuts", "?"],
  ];
  modal(`<div class="stack"><h2>Keyboard shortcuts</h2><div class="column shortcutList">
    ${keys.map(([action, key]) => `<div class="line"><span>${action}</span><kbd>${key}</kbd></div>`).join("")}
    </div></div><div class="actions"><button data-close>Done</button></div>`);
}
function setSelection({ start, end }) {
  clearRange();
  markIn = start;
  markOut = end;
  $("rangeMenu").open = false;
  showRange();
}
function selectClip() {
  const clip = clipAt(position);
  if (clip) setSelection(clip);
}
function monitorUpdate({ speed, monitor }) {
  if (!playback) return;
  prefs.playbackSpeed = speed;
  if (monitor > 0) prefs.unmutedVolume = monitor;
  prefs.monitorVolume = monitor;
  storePrefs();
  if (!$("monitor")) return native({ cmd: "setMonitor", ...project(), speed, monitor });
  const muted = monitor === 0;
  $("speed").value = String(speed);
  $("monitor").value = Math.round(monitor * 100);
  $("monitor").style.setProperty("--pct", monitor * 100 + "%");
  $("level").textContent = $("monitor").value + "%";
  $("monitorMute").innerHTML = icon(muted ? "muted" : "audio");
  $("monitorMute").title = muted ? "Unmute preview" : "Mute preview";
  $("monitorMute").setAttribute("aria-label", $("monitorMute").title);
  return native({ cmd: "setMonitor", ...project(), speed, monitor });
}
function bindTransport() {
  $("monitorMute").disabled = $("monitor").disabled = !playback.hasAudio && !edit.extras.music;
  click({ id: "play", run: togglePlay });
  click({ id: "prev", run: () => stepFrame(-1) });
  click({ id: "next", run: () => stepFrame(1) });
  click({ id: "split", run: split });
  click({ id: "start", run: () => setSelection({ start: position, end: markOut }) });
  click({ id: "end", run: () => setSelection({ start: markIn, end: position }) });
  click({ id: "clearSelection", run: () => setSelection({ start: null, end: null }) });
  click({ id: "before", run: () => setSelection({ start: 0, end: position }) });
  click({ id: "after", run: () => setSelection({ start: position, end: duration }) });
  click({ id: "selectClip", run: selectClip });
  if ($("restoreSelection"))
    click({
      id: "restoreSelection",
      run: () => {
        $("rangeMenu").open = false;
        restoreSelected();
      },
    });
  click({
    id: "delete",
    run: () => {
      const row = selectedPlaced();
      if (row) return deletePlaced(row);
      if (selectedTrack) return toggleSource(selectedTrack);
      if (pickedRanges) return trimRanges({ ranges: pickedRanges.ranges, restore: false });
      cutRange({ a: markIn, b: markOut });
    },
  });
  click({ id: "shortcuts", run: shortcuts });
  click({
    id: "monitorMute",
    run: () =>
      monitorUpdate({
        ...monitorOptions(),
        monitor: monitorOptions().monitor ? 0 : prefs.unmutedVolume || 1,
      }),
  });
  $("monitor").oninput = (event) => {
    $("level").textContent = event.target.value + "%";
  };
  $("monitor").onchange = (event) =>
    monitorUpdate({ ...monitorOptions(), monitor: Number(event.target.value) / 100 }).catch(failure);
  $("speed").onchange = (event) =>
    monitorUpdate({ ...monitorOptions(), speed: Number(event.target.value) }).catch(failure);
  if ($("generate"))
    click({
      id: "generate",
      run: () => {
        if (focusMode) $("focus").click();
        openTextPane("captions");
        $("transcribe")?.click();
      },
    });
}
async function stepFrame(count) {
  if (playing) await togglePlay();
  const fps = (playback.inputs.screen || playback.inputs.camera).fps || 30;
  await seekRelative(count / fps);
}
document.addEventListener("pointerdown", (event) => {
  const menu = $("rangeMenu");
  if (menu && !menu.contains(event.target)) menu.open = false;
});

function seekRelative(seconds) {
  if (page() !== "editor" || !railTime) return seek(position + seconds);
  return seek(railTime.source({ time: railTime.output(position) + seconds }));
}

function jumpBoundary(direction) {
  const edges = railEdges().map(railTime.output);
  const now = railTime.output(position);
  const time =
    direction < 0
      ? (edges.filter((edge) => edge < now - 1 / 600).at(-1) ?? 0)
      : (edges.find((edge) => edge > now + 1 / 600) ?? railTime.length);
  return seek(railTime.source({ time }));
}

async function playFaster() {
  const current = monitorOptions();
  const speed = playing ? ([1, 1.5, 2, 2.5].find((value) => value > current.speed) ?? 2.5) : 1;
  const token = opening;
  await monitorUpdate({ ...current, speed });
  if (token === opening && !playing) await togglePlay();
}

function zoomTimeline(next) {
  zoom = clamp({ value: next, min: 1, max: 8 });
  timeline();
  const pane = $("scroll");
  const x = $("playhead").getBoundingClientRect().left - pane.getBoundingClientRect().left;
  pane.scrollLeft += x - (pane.clientWidth + $("markers").offsetLeft) / 2;
}
