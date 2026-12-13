"use strict";

let railTime,
  videoClips = [],
  originalTime = false,
  selectedTrack = "";
const railSplits = () => edit.extras.segments.map((item) => item.time);
const railEdges = () => [...new Set(videoClips.flatMap((clip) => [clip.start, clip.end]))];
const clipAt = (time) =>
  videoClips.find((clip) => time >= clip.start && time < clip.end) ||
  videoClips.find((clip) => clip.start >= time) ||
  videoClips.at(-1);

function videoTiles(role) {
  let segment = -1;
  const segments = edit.extras.segments;
  return videoClips
    .map((clip, index) => {
      while (segments[segment + 1]?.time <= clip.start + 1e-6) ++segment;
      const scene = segments[segment]?.layout;
      const angle = scene?.cameraAngle ?? edit.extras.cameraAngle ?? 1;
      const feed = angle === 1 ? "camera" : "camera-" + Number(angle);
      const paused = scene?.pauseMessage ?? edit.extras.pauseMessage;
      const screen =
        (scene?.screenEnabled ?? edit.scene.screenEnabled) && has("screen") && !isHidden("screen");
      const track = role || (screen ? "screen" : feed);
      const width = clip.end - clip.start;
      const size = (100 * duration) / width;
      const offset = duration - width > 1e-6 ? (100 * clip.start) / (duration - width) : 0;
      const timing = `${precise(clip.start)} – ${precise(clip.end)}`;
      const trim = (left) =>
        `<span data-edge="${left ? "left" : "right"}" title="Drag to trim or restore this clip"></span>`;
      const hold = !role && paused;
      return `<span class="videoTile" data-film="${hold ? "" : track}" style="${railTime.style(clip)};background-size:${size}% 100%;background-position:${offset}% center; background-image:var(--film-${track},none)" data-clip="${index}" title="${timing}">
      ${hold ? `<span class="holdTile ellipsis">${esc(paused)}</span>` : ""}
      ${role ? "" : trim(true) + trim(false)}</span>`;
    })
    .join("");
}

function populateTiles() {
  const panel = $("lanes");
  const roles = new Set(
    all("[data-film]")
      .map((el) => el.dataset.film)
      .filter(Boolean),
  );
  const source = has("screen") ? "screen" : "camera";
  if (roles.has(source))
    clipPreview(take.directory).then((result) => {
      if (result && !panel.style.getPropertyValue("--film-" + source))
        panel.style.setProperty("--film-" + source, `url("${result.image}")`);
    });
  for (const track of roles) {
    if (!playback.inputs[track]) continue;
    mediaPreview({ directory: take.directory, track }).then((result) => {
      if (result) {
        panel.style.setProperty("--film-" + track, `url("${result.image}")`);
        if (result.filmstrip && track === "screen") panel.dataset.screenStrip = "ready";
      }
    });
  }
}

function trimClip({ start, end, restore }) {
  return trimRanges({ ranges: [{ start, end }], restore });
}

function trimRanges({ ranges, restore }) {
  const selection = mergeSelection(ranges).filter((part) => part.end - part.start >= 1 / 600 - 1e-8);
  if (!selection.length) return;
  const cuts = restore
    ? selection.reduce((previous, range) => restoreFootage({ cuts: previous, ...range }), edit.cuts)
    : [
        ...edit.cuts,
        ...selection.map(({ start, end }) => ({
          id: crypto.randomUUID(),
          start,
          end,
          kind: "manual",
          source: "user",
          isEnabled: true,
        })),
      ];
  if (restore && cuts.length === edit.cuts.length && cuts.every((cut, i) => cut === edit.cuts[i]))
    return notify("Select removed footage to restore it.");
  if (keptDuration({ cuts, duration }) < 1 / 600) return notify("Keep part of the recording.");
  clearRange();
  change(() => (edit.cuts = cuts));
  inspector();
}

function restoreSelected() {
  if (pickedRanges) return trimRanges({ ranges: pickedRanges.ranges, restore: true });
  if (markIn !== null && markOut !== null) {
    return trimClip({ start: Math.min(markIn, markOut), end: Math.max(markIn, markOut), restore: true });
  }
  const removed = map.removedRanges.find(
    (part) => position >= part.start - 0.001 && position <= part.end + 0.001,
  );
  if (removed) return trimClip({ ...removed, restore: true });
  notify("Place the playhead at a cut or select a removed range first.");
}

function beginTrim(event) {
  if (event.button !== 0 || busy) return;
  event.preventDefault();
  event.stopPropagation();
  const grip = event.currentTarget;
  const tile = grip.closest("[data-clip]");
  const left = grip.dataset.edge === "left",
    index = Number(tile.dataset.clip);
  const clip = videoClips[index],
    lane = tile.parentElement;
  const scale = railTime.length / lane.getBoundingClientRect().width;
  const initialTime = left ? clip.start : clip.end;
  const startX = event.clientX;
  const draft = document.createElement("span");
  draft.className = "trimDraft";
  draft.hidden = true;
  lane.appendChild(draft);
  tile.classList.add("trimming");
  grip.setPointerCapture(event.pointerId);
  let current;
  const update = (e) => {
    const delta = (e.clientX - startX) * scale;
    current = trimEdge({ clips: videoClips, index, left, delta, duration });
    const origin = railTime.output(initialTime),
      target = origin + current.time - initialTime;
    draft.hidden = current.end - current.start < 1 / 600;
    draft.style.left = railTime.percent(Math.max(0, Math.min(origin, target)));
    draft.style.width = railTime.percent(current.end - current.start);
    draft.classList.toggle("restore", current.restore);
    $("rangeStatus").textContent =
      (current.restore ? "Restore " : "Trim ") +
      precise(current.end - current.start) +
      " · " +
      (left ? "Start " : "End ") +
      precise(current.time);
  };
  const finish = () => {
    grip.onpointermove = grip.onlostpointercapture = grip.onpointerup = null;
    tile.classList.remove("trimming");
    draft.remove();
    showRange();
    document.removeEventListener("keydown", cancel, true);
  };
  const cancel = (e) => {
    if (e.key !== "Escape") return;
    e.preventDefault();
    e.stopImmediatePropagation();
    finish();
  };
  document.addEventListener("keydown", cancel, true);
  grip.onpointermove = update;
  grip.onlostpointercapture = finish;
  grip.onpointerup = (e) => {
    finish();
    if (Math.abs(e.clientX - startX) < 3) return;
    trimClip(trimEdge({ clips: videoClips, index, left, delta: (e.clientX - startX) * scale, duration }));
  };
}

function bindRailSelection() {
  for (const edge of all(".videoTile [data-edge]")) edge.onpointerdown = beginTrim;
  $("markers").oncontextmenu = (event) => {
    const bounds = event.currentTarget.getBoundingClientRect();
    const time = railTime.source({
      time: railTime.length * clamp({ value: (event.clientX - bounds.left) / bounds.width }),
    });
    if (keepPauseAt(time)) event.preventDefault();
  };
  $("markers").onpointerdown = (event) => {
    if (event.button !== 0 || busy) return;
    const target = event.currentTarget;
    const rect = target.getBoundingClientRect();
    const at = (e) => railTime.length * clamp({ value: (e.clientX - rect.left) / rect.width });
    const edges = railEdges().map(railTime.output);
    const snap = (e) => {
      const t = at(e);
      if (e.ctrlKey || e.metaKey) return t;
      let distance = (6 * railTime.length) / rect.width,
        result = t;
      for (const edge of edges) {
        const d = Math.abs(t - edge);
        if (d < distance) {
          distance = d;
          result = edge;
        }
      }
      return result;
    };
    const start = snap(event);
    if (event.isTrusted) target.setPointerCapture(event.pointerId);
    let dragged = false;
    const select = (e) => {
      if (!dragged) {
        if (Math.abs(e.clientX - event.clientX) <= 3) return;
        dragged = true;
        clearRange();
      }
      const end = snap(e);
      markIn = railTime.source({ time: Math.min(start, end) });
      markOut = railTime.source({ time: Math.max(start, end), ending: end !== start });
      showRange();
    };
    target.onpointermove = select;
    target.onlostpointercapture = () => {
      target.onpointermove = target.onpointerup = null;
    };
    target.onpointerup = (e) => {
      select(e);
      const time = railTime.source({ time: at(e) });
      const word = !dragged && speechAt({ event: e, time: at(e) });
      if (word) return selectSpoken({ event: e, target: word });
      const video = document.querySelector(".composite").getBoundingClientRect();
      if (!dragged && e.clientY >= video.top && e.clientY < video.bottom) {
        const part = videoClips.find((clip) => clip.start <= time && time < clip.end);
        if (part && (videoClips.length > 1 || e.detail > 1 || e.shiftKey || e.ctrlKey || e.metaKey)) {
          pickTimelineItems({ event: e, target: part, items: videoClips });
          if (!e.shiftKey && !e.ctrlKey && !e.metaKey) seek(time).catch(failure);
          return;
        }
      }
      if (!dragged) {
        clearRange();
        showRange();
      }
      seek(time).catch(failure);
    };
  };
}

function segmentLayout() {
  const current = currentScene();
  const layout = { ...copy(selectedSection()?.layout || {}), ...extractLayout(current), ...angles() };
  layout.pauseMessage = activePause() || "";
  layout.backdrop = fullBackdrop();
  layout.backgroundStyle = current.backgroundStyle;
  layout.backgroundAnimated = backgroundMoves();
  for (const key of canvasKeys) if (current[key] != null) layout[key] = copy(current[key]);
  return layout;
}

function addPart(part) {
  edit.extras.segments.push(part);
  edit.extras.segments.sort((a, b) => a.time - b.time);
}

let cuttingAngles = Promise.resolve();
function cutCamera(number) {
  const cameras = cameraChoices();
  if (
    cameras.length < 2 ||
    number > cameras.length + 1 ||
    !railTime.visible(position) ||
    position >= duration - 1 / 600
  )
    return;
  const paired = number === cameras.length + 1;
  const token = opening;
  const time = position;
  const layout = layoutName();
  const pending = preset({ id: paired ? "pair" : "camera", layout });
  cuttingAngles = cuttingAngles
    .catch(() => {})
    .then(async () => {
      const result = await pending;
      if (token !== opening || busy || layoutName() !== layout || page() !== "editor") return;
      const sections = edit.extras.segments;
      const existing = sections.find((part) => Math.abs(part.time - time) < 1 / 600);
      const previous = sections.filter((part) => part.time <= time).at(-1);
      const current = existing || previous;
      const first = paired ? cameras[0].id : cameras[number - 1].id;
      const second = cameras.find((camera) => camera.id !== first).id;
      const shot = {
        ...extractLayout(result),
        cameraAngle: first,
        secondCameraAngle: second,
        pauseMessage: "",
      };
      change(() => {
        edit.extras.hiddenVideoSources = (edit.extras.hiddenVideoSources || []).filter(
          (key) => key !== "Camera" && key !== "Second Camera",
        );
        if (existing) {
          Object.assign(existing.layout, shot);
          delete existing.transition;
        } else if (time < 1 / 600) {
          Object.assign(edit.scene, extractLayout(result));
          Object.assign(edit.extras, { cameraAngle: first, secondCameraAngle: second, pauseMessage: "" });
        } else {
          const part = copy(current?.layout || {});
          for (const key of canvasKeys) if (edit.scene[key] != null) part[key] ??= copy(edit.scene[key]);
          part.backdrop ??= edit.extras.backdrop ?? edit.scene.backgroundStyle;
          part.backgroundStyle ??= edit.scene.backgroundStyle;
          part.backgroundAnimated ??= edit.extras.backgroundAnimated ?? false;
          addPart({ time, layout: { ...part, ...shot } });
        }
      });
      if (tab === "layout" || tab === "cameras") inspector();
      await saved;
    });
  return cuttingAngles;
}
