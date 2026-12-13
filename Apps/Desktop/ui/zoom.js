"use strict";

let selectedZoomPoint = -1;
function eventPoints(event) {
  const amount = 1 - 1 / clamp({ value: event.targetScale, min: 1, max: 4 });
  const axis = (center) => (amount ? clamp({ value: ((center - 0.5) * 2) / amount, min: -1 }) : 0);
  const position = { x: axis(event.centerX), y: axis(event.centerY) };
  return ["startTime", "peakStart", "peakEnd", "endTime"].map((key) => ({
    time: clamp({ value: event[key], max: duration }),
    amount: key.startsWith("peak") ? amount : 0,
    position: { ...position },
    easing: "easeInOut",
  }));
}
function zoomPoints() {
  if (!edit || !has("screen")) return [];
  if (Array.isArray(edit.extras.zoomKeyframes)) return edit.extras.zoomKeyframes;
  const points = [
    ...edit.extras.manualZoom,
    ...(config().autoZoom ? clicks.map((event) => ({ ...event, targetScale: magnification() })) : []),
  ]
    .flatMap(eventPoints)
    .sort((a, b) => a.time - b.time);
  return points.filter((point, i) => !points[i + 1] || points[i + 1].time - point.time > 0.0001);
}
function zoomAtPlayhead() {
  if (!edit.extras.zoomEnabled) return false;
  const keys = edit.extras.zoomKeyframes;
  if (!keys) return zoomEvents().some((event) => position >= event.startTime && position < event.endTime);
  const index = keys.findIndex((key) => key.time >= position);
  return index < 0 ? keys.at(-1)?.amount > 0 : keys[index].amount > 0 || keys[index - 1]?.amount > 0;
}
function zoomCount() {
  const points = zoomPoints();
  return points.reduce(
    (count, point, index) =>
      count + Number(point.amount > 0.001 && (!index || points[index - 1].amount <= 0.001)),
    0,
  );
}
function replaceZoomPoints(points) {
  edit.extras.zoomKeyframes = points.map((point) => ({ ...point, id: point.id || crypto.randomUUID() }));
  edit.extras.manualZoom = [];
  config().autoZoom = false;
  edit.extras.zoomEnabled = true;
}
function zoomMarkers() {
  if (!edit.extras.zoomEnabled) return "";
  return zoomPoints()
    .map(
      (
        point,
        index,
      ) => `<button class="zoomPoint ${index === selectedZoomPoint ? "selected" : ""}" data-zoompoint="${index}"
   style="left:${railTime.left(point.time)}" ${railTime.visible(point.time) ? "" : "hidden"} title="Zoom point · ${precise(point.time)} · ${(1 / (1 - point.amount)).toFixed(2)}×"
   aria-label="Zoom point ${index + 1} at ${precise(point.time)}"><i></i></button>`,
    )
    .join("");
}
async function selectZoomPoint(index) {
  const point = zoomPoints()[index];
  if (!point || page() !== "editor") return;
  if (playing) await togglePlay();
  clearRange();
  showRange();
  selectedZoomPoint = index;
  if (tab !== "motion") document.querySelector('[data-tab="motion"]').click();
  all("[data-zoompoint]").forEach((button) =>
    button.classList.toggle("selected", Number(button.dataset.zoompoint) === index),
  );
  inspector();
  $("inspector").scrollTop = 0;
  await seek(point.time);
}
function zoomTimeRange({ points, index }) {
  return {
    min: index > 0 ? Math.min(points[index].time, points[index - 1].time + 0.01) : 0,
    max: index + 1 < points.length ? Math.max(points[index].time, points[index + 1].time - 0.01) : duration,
  };
}
function zoomPointPanel() {
  const points = zoomPoints(),
    index = selectedZoomPoint;
  const point = points[index];
  if (!point || !edit.extras.zoomEnabled) return "";
  const bounds = zoomTimeRange({ points, index });
  return `<div class="line"><h3>Zoom point</h3><div class="row">
    ${tool({ id: "previousZoom", glyph: "prev", label: "Previous zoom point" })}<small>${index + 1} / ${points.length}</small>
    ${tool({ id: "nextZoom", glyph: "next", label: "Next zoom point" })}</div></div>
    <div class="line"><label for="pointTime">Time</label><input id="pointTime" type="number" step=".01" min="${bounds.min}" max="${bounds.max}" value="${Number(point.time.toFixed(3))}"></div>
    ${slider({ id: "pointScale", label: "Zoom", min: 1, max: 4, step: 0.01, value: 1 / (1 - point.amount), unit: "×" })}
    ${["x", "y"].map((key) => slider({ id: "point" + key, label: key === "x" ? "Horizontal" : "Vertical", min: -100, max: 100, step: 1, value: point.position[key] * 100, unit: "%" })).join("")}
    <div class="column"><small>Easing</small>${segment({
      key: "curve",
      values: [
        { id: "linear", label: "Linear" },
        { id: "easeInOut", label: "Ease in and out" },
      ],
      value: point.easing,
    })}</div>
    <div class="line"><button class="quiet" id="closePoint">Done</button><button id="removePoint">Remove point</button></div>`;
}
async function modifyPoint({ index, attributes }) {
  const points = copy(zoomPoints());
  const point = points[index];
  if (!point) return;
  if (attributes) Object.assign(point, attributes);
  else points.splice(index, 1);
  selectedZoomPoint = attributes ? index : -1;
  const token = opening;
  change(() => replaceZoomPoints(points));
  inspector();
  await saved;
  if (token === opening && attributes && page() === "editor") await seek(point.time);
}
function bindZoomMarkers() {
  const points = zoomPoints();
  for (const button of all("[data-zoompoint]")) {
    const index = Number(button.dataset.zoompoint);
    button.onclick = (event) => {
      if (event.detail === 0) selectZoomPoint(index).catch(failure);
    };
    button.onpointerdown = (event) => {
      if (event.button !== 0) return;
      event.stopPropagation();
      const bounds = zoomTimeRange({ points, index });
      const lane = button.parentElement.getBoundingClientRect();
      let time = points[index].time;
      button.setPointerCapture(event.pointerId);
      button.onpointermove = (move) => {
        if (Math.abs(move.clientX - event.clientX) < 3) return;
        time = clamp({
          value: railTime.source({ time: ((move.clientX - lane.left) / lane.width) * railTime.length }),
          ...bounds,
        });
        button.style.left = railTime.left(time);
      };
      button.onpointercancel = () => {
        button.style.left = railTime.left(points[index].time);
        button.onpointermove = button.onpointerup = null;
      };
      button.onpointerup = async () => {
        button.onpointermove = button.onpointerup = null;
        try {
          if (time !== points[index].time) await modifyPoint({ index, attributes: { time } });
          await selectZoomPoint(index);
        } catch (error) {
          failure(error);
        }
      };
    };
  }
}
async function addZoomPoint() {
  const points = copy(zoomPoints());
  const index = points.findIndex((point) => Math.abs(point.time - position) < 0.01);
  if (index >= 0) return selectZoomPoint(index);
  const from = points.filter((point) => point.time < position).at(-1);
  const to = points.find((point) => point.time > position);
  const t = from && to ? (position - from.time) / (to.time - from.time) : 0;
  const weight = to?.easing === "linear" ? t : t * t * (3 - 2 * t);
  const interpolate = ({ a, b }) => a + (b - a) * weight;
  const start = from || to,
    end = to || from;
  const point = {
    time: position,
    easing: "easeInOut",
    amount: start ? interpolate({ a: start.amount, b: end.amount }) : 1 - 1 / magnification(),
    position: { x: 0, y: 0 },
  };
  if (start)
    for (const axis of ["x", "y"])
      point.position[axis] = interpolate({ a: start.position[axis], b: end.position[axis] });
  points.push(point);
  points.sort((a, b) => a.time - b.time);
  change(() => replaceZoomPoints(points));
  await selectZoomPoint(points.indexOf(point));
}
function bindZoomInspector() {
  if ($("addPoint")) click({ id: "addPoint", run: addZoomPoint });
  if (!$("pointTime")) return;
  const points = zoomPoints(),
    index = selectedZoomPoint,
    point = points[index];
  $("previousZoom").disabled = !index;
  $("nextZoom").disabled = index === points.length - 1;
  click({ id: "previousZoom", run: () => selectZoomPoint(index - 1) });
  click({ id: "nextZoom", run: () => selectZoomPoint(index + 1) });
  click({
    id: "closePoint",
    run: () => {
      selectedZoomPoint = -1;
      inspector();
      timeline();
    },
  });
  click({ id: "removePoint", run: () => modifyPoint({ index, attributes: null }) });
  const apply = (attributes) => modifyPoint({ index, attributes }).catch(failure);
  $("pointTime").onchange = (event) => {
    const time = event.target.valueAsNumber;
    const { min, max } = zoomTimeRange({ points, index });
    if (!(time >= min && time <= max)) {
      event.target.value = point.time;
      return notify("Choose a time between the adjacent zoom points.");
    }
    apply({ time });
  };
  $("pointScale").onchange = (event) => apply({ amount: 1 - 1 / event.target.valueAsNumber });
  for (const axis of ["x", "y"])
    $("point" + axis).onchange = (event) =>
      apply({ position: { ...point.position, [axis]: event.target.valueAsNumber / 100 } });
  all("[data-curve]").forEach((button) => (button.onclick = () => apply({ easing: button.dataset.curve })));
}
