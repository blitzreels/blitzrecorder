"use strict";

const sourceTracksHidden = () => prefs.collapsedTracks !== false;
const timelineHeightKey = () => (sourceTracksHidden() ? "compactTimelineHeight" : "timelineHeight");
let markIn = null,
  markOut = null,
  zoom = 1,
  activeScene = 0;
function clearRange() {
  markIn = markOut = null;
}
function showRange() {
  const hasRange = markIn !== null && markOut !== null && Math.abs(markOut - markIn) > 0.035;
  if (!$("range")) return;
  if ($("audioRegions")) renderAudioRegions();
  $("range").hidden = !hasRange;
  $("delete").disabled = !hasRange;
  $("rangeStatus").textContent = hasRange
    ? `Selected ${precise(Math.min(markIn, markOut))} – ${precise(Math.max(markIn, markOut))} · ${precise(Math.abs(markOut - markIn))}`
    : markIn !== null
      ? `In ${precise(markIn)} · Press O to mark the end.`
      : markOut !== null
        ? `Out ${precise(markOut)} · Press I to mark the start.`
        : "Drag to select a range. Press Delete to cut. Space to play. Ctrl Z to undo.";
  if (hasRange) {
    $("range").style.left = (100 * Math.min(markIn, markOut)) / duration + "%";
    $("range").style.width = (100 * Math.abs(markOut - markIn)) / duration + "%";
  }
}
function cutRange({ a, b }) {
  if (a === null || b === null || Math.abs(a - b) < 0.035) return;
  const start = Math.min(a, b),
    end = Math.max(a, b);
  if (start <= 0 && end >= duration - 0.01) return notify("Keep part of the recording.");
  clearRange();
  change(() =>
    edit.cuts.push({ id: crypto.randomUUID(), start, end, kind: "manual", source: "user", isEnabled: true }),
  );
  inspector();
}
function split() {
  if (
    position < 0.04 ||
    duration - position < 0.04 ||
    edit.extras.segments.some((s) => Math.abs(s.time - position) < 0.04)
  ) {
    return notify("Move the playhead inside a clip to split it.");
  }
  change(() => {
    const current = currentScene();
    const layout = extractLayout(current);
    layout.pauseMessage = activePause() || "";
    if (current.backdrop) layout.backdrop = current.backdrop;
    edit.extras.segments.push({ time: position, layout });
    edit.extras.segments.sort((a, b) => a.time - b.time);
  });
  notify("Split at " + precise(position) + ". Layout changes apply to this segment.");
}
function positionCamera() {
  if (!edit || page() === "library" || recording) {
    $("pip").hidden = true;
    return;
  }
  const scene = currentScene();
  const pip = $("pip");
  pip.hidden = sceneId() !== "pip" || !has("camera") || !has("screen");
  if (pip.hidden) return;
  const pad = scene.canvasPadding,
    frame = scene.cameraFrame;
  if (page() === "editor" && edit.extras.smartCamera && zoomAtPlayhead()) {
    pip.hidden = true;
    return;
  }
  const toPct = (value) => 100 * value * (1 - 2 * pad) + "%";
  Object.assign(pip.style, {
    width: toPct(frame.width),
    height: toPct(frame.height),
    left: toPct(frame.x + pad / (1 - 2 * pad)),
    top: toPct(frame.y + pad / (1 - 2 * pad)),
  });
}
$("pip").onpointerdown = (event) => {
  const pip = $("pip"),
    bounds = $("stage").getBoundingClientRect();
  const frame = currentScene().cameraFrame;
  const resize = event.target.tagName === "I";
  const scale = 1 - 2 * edit.scene.canvasPadding;
  let next = { ...frame };
  pip.setPointerCapture(event.pointerId);
  pip.classList.add("drag");
  pip.onpointermove = (e) => {
    const dx = (e.clientX - event.clientX) / bounds.width / scale,
      dy = (e.clientY - event.clientY) / bounds.height / scale;
    if (resize) {
      next.width = clamp({ value: frame.width + dx, min: 0.1, max: 1 - frame.x });
      next.height = clamp({ value: frame.height + dy, min: 0.1, max: 1 - frame.y });
    } else {
      next.x = clamp({ value: frame.x + dx, max: 1 - frame.width });
      next.y = clamp({ value: frame.y + dy, max: 1 - frame.height });
    }
    const pad = edit.scene.canvasPadding;
    Object.assign(pip.style, {
      left: 100 * (pad + next.x * scale) + "%",
      top: 100 * (pad + next.y * scale) + "%",
      width: 100 * next.width * scale + "%",
      height: 100 * next.height * scale + "%",
    });
  };
  pip.onlostpointercapture = () => {
    pip.classList.remove("drag");
    pip.onpointermove = null;
    change(() => Object.assign(frame, next));
  };
};
function updatePosition() {
  if (!edit || page() === "capture") return;
  if ($("play")) $("play").innerHTML = icon(playing ? "pause" : "play");
  if ($("clock")) $("clock").textContent = timecode(position);
  if ($("scrub") && document.activeElement !== $("scrub")) {
    $("scrub").value = position;
    $("scrub").style.setProperty("--pct", (100 * position) / duration + "%");
  }
  if ($("playhead")) {
    $("playhead").style.left = (100 * position) / duration + "%";
    if (playing && zoom > 1) {
      const area = $("scroll");
      const x = $("playhead").getBoundingClientRect().left - area.getBoundingClientRect().left;
      const label = $("markers").offsetLeft;
      if (x > area.clientWidth - 18 || x < label) area.scrollLeft += x - label - 12;
    }
  }
  updateTitles();
  updateCaption();
  all("[data-word]").forEach((button) => {
    const word = transcript?.words?.[Number(button.dataset.word)];
    button.classList.toggle("hot", !!word && word.startTime <= position && position < word.endTime);
  });
  const sceneIndex = edit.extras.segments.filter((section) => section.time <= position).length;
  if (sceneIndex !== activeScene && page() === "editor" && playback && tab === "layout") inspector();
  activeScene = sceneIndex;
  positionCamera();
}
async function togglePlay() {
  if (!playback || page() === "capture" || busy) return;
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
  const ctx = $("wave").getContext("2d");
  ctx.clearRect(0, 0, 1000, 44);
  ctx.fillStyle = "#4bcda5";
  const step = 1000 / playback.peaks.length;
  playback.peaks.forEach((v, i) =>
    ctx.fillRect(step * i, 22 - 20 * v, Math.max(1, step - 1), Math.max(1, 40 * v)),
  );
}
function audioLevels() {
  const media = playback;
  if (media.analysis) return media.analysis;
  media.analysis = native({ cmd: "audioLevels", ...project() })
    .then((result) => {
      const values = result.rmsDb;
      const count = Math.min(300, values.length);
      const peaks = Array(count).fill(0);
      for (let i = 0; i < values.length; i++) {
        const bin = Math.floor((i * count) / values.length);
        peaks[bin] = Math.max(peaks[bin], Math.pow(10, values[i] / 20));
      }
      const max = Math.max(0.01, ...peaks);
      media.peaks = peaks.map((v) => v / max);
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
  const scroll = $("scroll")?.scrollLeft || 0;
  const top = $("scroll")?.scrollTop || 0;
  const pitch = (duration * 90) / Math.max(1, $("timeline").clientWidth * zoom - 254);
  const interval =
    [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200, 14400].find(
      (n) => n >= pitch,
    ) || 28800;
  const ticks = Array.from(
    { length: Math.ceil(duration / interval - 0.00001) },
    (_, index) => index * interval,
  );
  const fraction = (time) => (100 * time) / duration + "%";
  function lane({ name, glyph, kind = "", body = "", short = false, track }) {
    const visible = track && currentScene()[track + "Enabled"];
    return `<div class="track ${short ? "short" : ""}"><div class="row label">${icon(glyph)}${name}
      ${track ? tool({ id: "toggle" + track, glyph: visible ? "eye" : "privacy", label: (visible ? "Hide " : "Show ") + name }) : ""}</div>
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
    ${lane({ name: "Video", glyph: "library", kind: "media composite" })}
    ${lane({ name: "Transcript", glyph: "text", short: true, body: transcript?.text ? esc(transcript.text) : playback.hasAudio ? '<button id="generate">Generate transcript</button>' : "No audio to transcribe" })}
    ${lane({
      name: "Zoom",
      glyph: "zoom",
      short: true,
      kind: "zoomLane",
      body: zoomMarkers(),
    })}
    ${edit.extras.textOverlays.length ? lane({ name: "Text", glyph: "text", short: true, body: edit.extras.textOverlays.map((item) => `<span class="textClip ellipsis" style="left:${fraction(item.start)};width:${fraction(item.end - item.start)}">${esc(item.text)}</span>`).join("") }) : ""}
    ${
      edit.captions.cues.length
        ? lane({
            name: "Captions",
            glyph: "text",
            short: true,
            body: edit.captions.cues
              .map(
                (cue, i) =>
                  `<button class="cueClip ellipsis ${edit.captions.isEnabled ? "" : "muted"}" data-timedcue="${i}" style="left:${fraction(cue.start)};width:${fraction(cue.end - cue.start)}" title="${esc(cue.text)}">${esc(cue.text)}</button>`,
              )
              .join(""),
          })
        : ""
    }
    ${has("screen") && !sourceTracksHidden() ? lane({ name: "Screen", glyph: "screen", kind: "media screen", track: "screen" }) : ""}
    ${has("camera") && !sourceTracksHidden() ? lane({ name: "Camera", glyph: "camera", kind: "media camera", track: "camera" }) : ""}
    ${playback.hasAudio ? lane({ name: "Audio", glyph: "audio", kind: "audio", body: '<canvas id="wave" width="1000" height="44"></canvas>' + audioMarkers() }) : ""}
    ${edit.extras.music ? lane({ name: "Music", glyph: "music", kind: "music" + (edit.extras.music.muted ? " muted" : ""), body: esc(edit.extras.music.title) + (edit.extras.music.missing ? " · Missing" : edit.extras.music.muted ? " · Muted" : " · " + Math.round(100 * edit.extras.music.volume) + "%") }) : ""}
    <div id="markers">${edit.extras.segments.map((s) => `<i class="splitAt" style="left:${fraction(s.time)}"></i>`).join("")}
    ${map.removedRanges.map((c) => `<i class="cut" style="left:${fraction(c.start)};width:${fraction(c.end - c.start)}"></i>`).join("")}
    ${cleanupMarkers(fraction)}<i id="range" hidden></i><i id="playhead"></i></div></div></div>
    <footer class="line"><span id="rangeStatus"></span><span>Edited ${precise(map.editedDuration)} · ${edit.extras.segments.length + 1} ${edit.extras.segments.length ? "clips" : "clip"}</span></footer>`;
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
  for (const key of ["screen", "camera"]) {
    if (!has(key)) continue;
    const elements = all("." + key + ".media" + (key === "screen" || !has("screen") ? ", .composite" : ""));
    if (!elements.length) continue;
    if (key === (has("screen") ? "screen" : "camera")) {
      clipPreview(take.directory).then((result) => {
        if (result)
          elements.forEach((element) => {
            if (!element.style.backgroundImage) element.style.backgroundImage = `url("${result.image}")`;
          });
      });
    }
    mediaPreview({ directory: take.directory, track: key }).then((result) => {
      if (!result) return;
      elements.forEach((el) => {
        if (result.filmstrip) el.style.backgroundSize = "100% 100%";
        el.style.backgroundImage = `url("${result.image}")`;
      });
    });
    if (sourceTracksHidden()) continue;
    click({
      id: "toggle" + key,
      run: () => {
        const next = !currentScene()[key + "Enabled"],
          other = key === "screen" ? "camera" : "screen";
        const scenes = [edit.scene, ...edit.extras.segments.map((item) => item.layout)];
        if (!next && scenes.some((item) => !item[other + "Enabled"]))
          return notify("Keep one video track visible in each scene.");
        change(() =>
          scenes.forEach((item) => {
            item[key + "Enabled"] = next;
            item.layerOrder = ["screen", "camera"];
          }),
        );
        inspector();
      },
    });
  }
  bindZoomMarkers();
  all("[data-timedcue]").forEach(
    (button) =>
      (button.onclick = () =>
        selectCaption(edit.captions.cues[Number(button.dataset.timedcue)]).catch(failure)),
  );
  bindTransport();
  click({
    id: "fit",
    run: () => {
      zoom = 1;
      timeline();
    },
  });
  $("zoom").onchange = (e) => {
    zoom = Number(e.target.value);
    timeline();
  };
  click({
    id: "toggleTracks",
    run: () => {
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
  $("markers").oncontextmenu = (event) => {
    const rect = event.currentTarget.getBoundingClientRect();
    if (keepPauseAt(duration * clamp({ value: (event.clientX - rect.left) / rect.width })))
      event.preventDefault();
  };
  $("markers").onpointerdown = (event) => {
    if (event.button !== 0) return;
    const target = $("markers");
    const bounds = target.getBoundingClientRect();
    const at = (e) => duration * clamp({ value: (e.clientX - bounds.left) / bounds.width });
    const origin = at(event);
    clearRange();
    showRange();
    target.setPointerCapture(event.pointerId);
    target.onpointermove = (e) => {
      if (Math.abs(e.clientX - event.clientX) > 3) {
        markIn = origin;
        markOut = at(e);
        showRange();
      }
    };
    target.onpointerup = (e) => {
      target.onpointermove = null;
      seek(at(e));
    };
  };
  showRange();
  updatePosition();
}
document.addEventListener("keydown", (event) => {
  if ($("sheet").open || ["INPUT", "SELECT", "TEXTAREA"].includes(event.target.tagName)) return;
  const key = event.key.toLowerCase(),
    mod = event.ctrlKey || event.metaKey;
  if (key === "escape" && busy && page() === "capture") {
    cancelCountdown = true;
    return;
  }
  if (busy) return;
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
  if (mod && key === "n") {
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
  if (page() === "capture") {
    if (mod && key === "l" && !recording) {
      event.preventDefault();
      $("live").click();
      return;
    }
    if (!mod && ["1", "2", "3", "4"].includes(key)) {
      event.preventDefault();
      all("#scenes button")[Number(key) - 1]?.click();
      return;
    }
    if (key === "escape" && !recording) $("back").click();
    if (mod && key === "r") {
      event.preventDefault();
      $(recording ? "stop" : "record").click();
    }
    return;
  }
  if (!playback) return;
  if (key === " ") {
    event.preventDefault();
    togglePlay();
    return;
  }
  if (key === "arrowleft" || key === "arrowright") {
    event.preventDefault();
    const direction = key === "arrowleft" ? -1 : 1;
    (event.shiftKey ? seek(position + direction * 5) : stepFrame(direction)).catch(failure);
    return;
  }
  if (page() !== "editor") return;
  if (mod && (key === "a" || key === "e")) {
    event.preventDefault();
    $(key === "a" ? "selectClip" : "export").click();
    return;
  }
  if (!mod && key === "m") {
    event.preventDefault();
    $("monitorMute").click();
    return;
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
  if (!mod && key === "k" && has("screen")) {
    event.preventDefault();
    addZoomPoint().catch(failure);
    return;
  }
  if (
    !mod &&
    ["delete", "backspace"].includes(key) &&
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
  const action = { i: "start", o: "end", delete: "delete", backspace: "delete", x: "delete", s: "split" }[
    key
  ];
  if (!mod && action) {
    event.preventDefault();
    $(action).click();
  }
});
