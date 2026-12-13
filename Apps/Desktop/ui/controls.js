"use strict";

const $ = (id) => document.getElementById(id);
const all = (selector) => Array.from(document.querySelectorAll(selector));
const clamp = ({ value, min = 0, max = 1 }) => Math.min(max, Math.max(min, value));
const copy = (value) => JSON.parse(JSON.stringify(value));
const esc = (value) =>
  String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
const paths = {
  phone: "M7 2h10q2 0 2 2v16q0 2-2 2H7q-2 0-2-2V4q0-2 2-2 M10 5h4 M11 19h2",
  sidebar: "M3 4h18v16H3z M9 4v16 M5.5 8h1 M5.5 12h1",
  send: "M2 10 22 2l-8 20-3-9z M11 13 22 2",
  terminal: "M2 4h20v16H2z M6 9l3 3-3 3 M12 15h5",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0 M15 15l6 6",
  warning: "M12 3 2 21H22Z M12 9V14 M12 17V18",
  window: "M3 4H21V20H3Z M3 9H21 M6 6.5H7 M9 6.5H10",
  crop: "M6 2V18H22 M2 6H18V22",
  filters: "M3 7h18 M6 12h12 M9 17h6",
  file: "M5 3h10l4 4v14H5z M14 3v6h5 M9 13h6 M9 17h4",
  info: "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0 M12 7v1 M12 11v6",
  shield: "M12 2l8 3v7q0 6-8 10-8-4-8-10V5z M8 12l3 3 5-6",
  tune: "M3 6h4 M11 6h10 M3 12h10 M17 12h4 M3 18h4 M11 18h10 M7 4h4v4H7z M13 10h4v4h-4z M7 16h4v4H7z",
  ai: "M10 3C10 10 8 12 2 12C8 12 10 15 10 21C10 15 12 12 18 12C12 12 10 10 10 3Z M19 2v6 M16 5h6",
  external: "M13 4h7v7 M20 4 9 15 M9 5H4v15h15v-5",
  link: "M10 14l4-4 M8 11l-3 3a4 4 0 0 0 5 6l4-4 M10 8l4-4a4 4 0 0 1 6 5l-4 4",
  library: "M3 7h18v13H3z M6 4h12 M9 11h6",
  edit: "M9 8a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0 M9 17a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0 M8 10l13 8 M8 15 21 5",
  folder: "M2 5h8l2 3h10v12H2z M2 10h20",
  drive: "M3 13 6 5h12l3 8v5H3z M3 13h18 M15 15.5h.2 M18 15.5h.2",
  organize: "M15 5l4 4 M4 16L17 3Q18 2 19 3L21 5Q22 6 21 7L8 20L3 21Z",
  settings:
    "M12 2l2 3 4-1 2 3-1 3 3 2-1 4-3 1-1 4h-4l-2-2-4 1-2-3 1-3-4-2 1-4 4-1 1-4z M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0",
  back: "M15 5l-7 7 7 7",
  arrow: "M9 6l6 6-6 6",
  mail: "M2 4h20v16H2z M2 5l10 8L22 5",
  next: "M4 12h16 M14 6l6 6-6 6",
  down: "M6 9l6 6 6-6",
  screen: "M2 4h20v13H2z M12 17v4 M7 21h10",
  camera: "M2 6h13v13H2z M15 10l7-4v12l-7-4",
  layout: "M2 4h20v16H2z M12 4v16",
  panel: "M2 4h20v16H2z M15 4v16",
  color: "M12 10a5 5 0 1 1 .01 0 M8 20a5 5 0 1 1 .01 0 M16 20a5 5 0 1 1 .01 0",
  photo: "M3 4h18v16H3z M3 16l5-5 5 5 3-3 5 5 M17 8a1.4 1.4 0 1 1-2.8 0 1.4 1.4 0 1 1 2.8 0",
  more: "M5 12h.2 M12 12h.2 M19 12h.2",
  background: "M2 8l10-5 10 5-10 5z M2 12l10 5 10-5 M2 16l10 5 10-5",
  motion: "M4 3l15 10-7 1-2 7z M12 2l3 3 M16 2l3 3",
  notes: "M5 3h14a2 2 0 0 1 2 2v10l-6 6H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Z M15 21v-6h6 M7 8h10 M7 12h6",
  mark: "M6 4a1 1 0 0 1 1-1h10a1 1 0 0 1 1 1v17l-6-4-6 4Z M9 9h6 M12 6v6",
  text: "M3 19 9 4l6 15 M5 14h8 M21 19V10 M21 12c-6-6-8 11 0 5",
  cleanup: "M2 10v4 M6 6v12 M10 3v18 M14 8v8 M18 6v12 M22 10v4",
  muted: "M3 9h4l5-5v16l-5-5H3z M16 9l6 6 M16 15l6-6",
  keys: "M2 5h20v14H2z M5 9h1 M9 9h1 M13 9h1 M17 9h1 M5 12h1 M9 12h1 M13 12h1 M17 12h1 M8 15h8",
  fit: "M4 5v14 M20 5v14 M8 12h8 M10 9l-3 3 3 3 M14 9l3 3-3 3",
  range: "M4 3v15h17 M3 6h16v15 M9 4v4 M14 16v4",
  zoomOut: "M16 10a6 6 0 1 1-12 0 6 6 0 1 1 12 0 M15 15l6 6 M7 10h6",
  music: "M9 17V5l12-2v12 M9 5v4l12-2 M9 17a3 3 0 1 1-3-3h3z M21 15a3 3 0 1 1-3-3h3z",
  audio: "M3 9h4l5-5v16l-5-5H3z M16 8q4 4 0 8 M19 5q7 7 0 14",
  mic: "M9 5a3 3 0 1 1 6 0v7a3 3 0 1 1-6 0z M5 11a7 7 0 0 0 14 0 M12 18v4",
  eye: "M2 12Q12 -2 22 12Q12 26 2 12 M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
  privacy: "M2 12Q12 -2 22 12Q12 26 2 12 M3 3l18 18",
  grid: "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z",
  list: "M3 5h1 M3 12h1 M3 19h1 M8 5h13 M8 12h13 M8 19h13",
  profiles: "M5 6V3h14v3 M4 10V7h16v3 M3 11h18v10H3z",
  guides: "M2 8h20 M2 16h20 M8 2v20 M16 2v20",
  export: "M5 10H3v11h18V10h-2 M12 15V2 M7 7l5-5 5 5",
  import: "M3 15v6h18v-6 M12 2v14 M7 11l5 5 5-5",
  refresh: "M20 4v6h-6 M20 10a8 8 0 1 0-1 7",
  undo: "M9 5 3 11l6 6 M3 11h11q7 0 7 8",
  redo: "M15 5l6 6-6 6 M21 11H10q-7 0-7 8",
  play: "M7 4v16l13-8z",
  pause: "M6 5h4v14H6z M14 5h4v14h-4z",
  prev: "M5 5v14 M19 5 8 12l11 7z",
  next: "M19 5v14 M5 5l11 7-11 7z",
  plus: "M12 4v16 M4 12h16",
  close: "M5 5l14 14 M19 5 5 19",
  trash: "M4 6h16 M9 6V3h6v3 M6 6l1 15h10l1-15 M10 10v7 M14 10v7",
  check: "M3 13l6 6L21 5",
  shrink: "M3 9h6V3 M15 3v6h6 M21 15h-6v6 M9 21v-6H3",
  hideControls: "M5 13h14",
  focus: "M3 9V3h6 M15 3h6v6 M21 15v6h-6 M9 21H3v-6",
  landscape: "M2 5h20v14H2z",
  copy: "M9 9h12v12H9zM15 5V3H3v12h2",
  vertical: "M6 2h12v20H6z",
  square: "M4 4h16v16H4z",
  record: "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0 M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0",
  zoom: "M16 10a6 6 0 1 1-12 0 6 6 0 1 1 12 0 M15 15l6 6 M10 7v6 M7 10h6",
};
function icon(name) {
  const fill = ["play", "pause", "next", "prev"].includes(name) ? "currentColor" : "none";
  return `<svg aria-hidden="true" viewBox="0 0 24 24" fill="${fill}" stroke="currentColor"
    stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="${paths[name]}"/></svg>`;
}
function tool({ id, glyph, label, active = false }) {
  return `<button id="${id}" class="icon ${active ? "on" : ""}" title="${label}" aria-label="${label}">${icon(glyph)}</button>`;
}
function picker({ id, label, values, value }) {
  return `<div class="picker"><select id="${id}" aria-label="${esc(label)}">${values
    .map(
      (option) =>
        `<option value="${esc(option.id)}" ${String(option.id) === String(value) ? "selected" : ""}>${esc(option.label)}</option>`,
    )
    .join("")}</select>${icon("down")}</div>`;
}
function toggle({ id, label, on }) {
  return `<div class="line"><span>${esc(label)}</span><button class="switch ${on ? "on" : ""}" id="${id}"
    role="switch" aria-checked="${!!on}" aria-label="${esc(label)}"></button></div>`;
}
function slider({ id, label, min = 0, max, step = 1, value, unit = "" }) {
  const pct = (100 * (value - min)) / (max - min);
  return `<label class="column"><span class="line">${label}<output>${Number(value.toFixed(2))}${unit}</output></span>
    <input type="range" min="${min}" max="${max}" step="${step}" value="${value}" data-unit="${unit}"
     style="--pct:${pct}%" id="${id}" aria-label="${label}"></label>`;
}
function segment({ key, values, value }) {
  return `<div class="seg">${values
    .map(
      (option) => `<button data-${key}="${esc(option.id)}"
    class="${value === option.id ? "active" : ""}" aria-pressed="${value === option.id}">
    ${option.icon ? icon(option.icon) : ""}${option.label}</button>`,
    )
    .join("")}</div>`;
}
function timecode(seconds) {
  const s = Math.max(0, seconds || 0);
  return [Math.floor(s / 60), Math.floor(s % 60)].map((n) => String(n).padStart(2, "0")).join(":");
}
const precise = (seconds) => timecode(seconds) + "." + Math.floor((seconds * 10) % 10);
let toastTimer;
function notify(message) {
  clearTimeout(toastTimer);
  delete $("toast").dataset.success;
  $("toast").textContent = message;
  $("toast").hidden = false;
  toastTimer = setTimeout(() => ($("toast").hidden = true), 4300);
}
function modal(markup) {
  $("sheet").innerHTML = markup;
  if (!$("sheet").open) $("sheet").showModal();
  const close = $("sheet").querySelector("[data-close]");
  if (close) close.onclick = () => $("sheet").close();
}
function failure(error) {
  const message = error.message || String(error);
  if ($("sheet").open) {
    modal(
      `<div class="stack"><h2>BlitzRecorder</h2><p>${esc(message)}</p><button data-close>Close</button></div>`,
    );
  } else notify(message);
}
function click({ id, run }) {
  $(id).onclick = async (event) => {
    try {
      await run(event);
    } catch (error) {
      failure(error);
    }
  };
}
document.addEventListener("input", (event) => {
  const input = event.target;
  if (input.type !== "range") return;
  const { min, max, value } = input;
  input.style.setProperty("--pct", ((value - min) * 100) / (max - min) + "%");
  const output = input.closest("label")?.querySelector("output");
  if (output) output.value = value + input.dataset.unit;
});
window.addEventListener("unhandledrejection", (event) => failure(event.reason));
