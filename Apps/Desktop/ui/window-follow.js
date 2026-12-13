"use strict";

function recordingWindowSource() {
  const target = init.devices.screen.find((item) => item.id === capture.screen);
  return !capture.region && target?.isWindow ? target : null;
}

function stableWindow({ state, candidate }) {
  if (!candidate) {
    state.pending = null;
    return null;
  }
  if (candidate.id === state.current.id) {
    state.pending = state.dismissed = state.suggestion = null;
    return null;
  }
  const key = candidate.id + "/" + candidate.owner;
  if (key !== state.dismissed) state.dismissed = null;
  if (state.pending !== key) {
    state.pending = key;
    state.suggestion = null;
    return null;
  }
  return state.dismissed === key ? null : candidate;
}

let windowWatch = null;

function startWindowWatch() {
  const current = recordingWindowSource();
  windowWatch = current ? { current, next: 0, querying: false, updating: false, menu: false } : null;
}

function followSwitch(id) {
  return toggle({ id, label: "Follow active window", on: prefs.followActiveWindow === true });
}

function bindFollowSwitch(id) {
  const control = $(id);
  if (!control) return;
  control.title = "Automatically record the app window you switch to. Leave off to ask before switching.";
  control.onclick = () => {
    const on = (prefs.followActiveWindow = !prefs.followActiveWindow);
    for (const name of ["followActive", "followLive"]) {
      $(name)?.classList.toggle("on", on);
      $(name)?.setAttribute("aria-checked", String(on));
    }
    storePrefs();
    if (windowWatch) {
      windowWatch.suggestion = windowWatch.pending = windowWatch.dismissed = null;
      paintWindowNotice();
    }
  };
}

function nativeRecordingMode(mode) {
  if (mode === "large") {
    if (windowWatch?.menu) return "windows";
    if (showsLiveNotes(mode)) return "notes";
    if ($("windowNotice") && !$("windowNotice").hidden) return "largePrompt";
  }
  if (mode === "discreet" && $("windowNotice") && !$("windowNotice").hidden) return "smallPrompt";
  return mode;
}

function paintWindowNotice() {
  const state = windowWatch;
  const panel = $("windowNotice");
  if (!state || !panel) return;
  const { suggestion, notice } = state;
  const hidden = paused || state.menu || liveMode === "hidden" || !(suggestion || notice);
  const changed = hidden !== panel.hidden;
  panel.hidden = hidden;
  if (hidden) {
    panel.replaceChildren();
  } else if (notice) {
    if (panel.textContent === notice && !changed) return;
    panel.innerHTML = icon("window") + `<strong title="${esc(notice)}">${esc(notice)}</strong>`;
  } else if (panel.dataset.target !== suggestion.id || !$("acceptWindow")) {
    panel.dataset.target = suggestion.id;
    panel.innerHTML = `${icon("window")}<div class="grow"><small>Not being recorded</small>
      <strong title="${esc(suggestion.label)}">${esc(suggestion.label)}</strong></div>
      <button id="acceptWindow" class="primary">Switch</button>
      ${tool({ id: "keepWindow", glyph: "close", label: "Keep recording the current window" })}`;
    $("acceptWindow").onclick = () => switchRecordingWindow({ target: state.suggestion, follow: false });
    $("keepWindow").onclick = () => {
      state.dismissed = suggestion.id + "/" + suggestion.owner;
      state.suggestion = null;
      paintWindowNotice();
    };
  }
  if (changed && document.body.dataset.hud && !changingControls && !showsLiveNotes(liveMode)) {
    changeControls({ mode: liveMode, remember: false }).catch(failure);
  }
}

async function switchRecordingWindow({ target, follow }) {
  const state = windowWatch;
  if (!state || !recording || paused || !target || state.updating) return;
  state.updating = true;
  state.suggestion = null;
  state.notice = "Switching to " + target.label + "…";
  paintWindowNotice();
  try {
    const current = await native({ cmd: "switchWindow", screen: target.id, owner: target.owner, follow });
    if (state !== windowWatch) return;
    state.current = current;
    state.pending = state.dismissed = null;
    state.notice = "Recording " + current.label;
    const field = $("screen");
    if (field && field.selectedOptions.length) field.selectedOptions[0].textContent = current.label;
    if (state.menu) await toggleRecordingWindows();
  } catch (error) {
    if (state !== windowWatch) return;
    state.dismissed = state.pending;
    state.notice = "Still recording " + state.current.label;
    if (!follow) failure(error);
  } finally {
    state.updating = false;
    state.until = performance.now() + 2600;
    paintWindowNotice();
  }
}

async function refreshFocusedWindow() {
  const state = windowWatch;
  if (!state || !recording || paused || state.updating || state.querying || state.menu) return;
  const now = performance.now();
  if (now < state.next) return;
  state.next = now + 240;
  if (now >= state.until && state.notice) {
    state.notice = null;
    paintWindowNotice();
  }
  if (liveMode === "hidden" && !prefs.followActiveWindow) return;
  state.querying = true;
  try {
    const { windows } = await native({ cmd: "recordingWindows", focused: true });
    if (state !== windowWatch || !recording || paused || state.updating || state.menu) return;
    const ready = stableWindow({ state, candidate: windows[0] });
    if (ready && prefs.followActiveWindow) {
      await switchRecordingWindow({ target: ready, follow: true });
      return;
    }
    if (ready) state.suggestion = ready;
    paintWindowNotice();
  } catch {
    state.next = performance.now() + 2000;
  } finally {
    state.querying = false;
  }
}

function updateWindowMenu() {
  const state = windowWatch;
  const menu = $("recordingWindows");
  if (!state || !menu) return;
  const visible = state.menu && ["window", "large"].includes(liveMode);
  if (state.menu && !visible) state.menu = false;
  if (visible) {
    for (const button of menu.querySelectorAll("[data-window-choice]"))
      button.disabled = paused || button.dataset.current === "true";
    if ($("followLive")) $("followLive").disabled = paused;
  }
  menu.hidden = !visible;
  $("chooseWindow").disabled = paused && !visible;
  $("chooseWindow").classList.toggle("on", visible);
  $("chooseWindow").setAttribute("aria-pressed", String(visible));
  paintWindowNotice();
}

async function toggleRecordingWindows() {
  const state = windowWatch;
  if (!recording || !state || (paused && !state.menu)) return;
  if (state.menu) {
    state.menu = false;
    $("recordingWindows").replaceChildren();
  } else {
    const { windows } = await native({ cmd: "recordingWindows", focused: false });
    if (!recording || state !== windowWatch || paused) return;
    state.menu = true;
    if (liveCall) liveCall.shown = false;
    state.suggestion = state.pending = null;
    const list = windows
      .map(
        (
          item,
          index,
        ) => `<button data-window-choice="${index}" data-current="${item.id === state.current.id}" title="${esc(item.label)}"
      ${item.id === state.current.id ? "disabled" : ""}>${icon("window")}<span>${esc(item.label)}</span>
      ${item.id === state.current.id ? icon("check") : `<small>${item.width} × ${item.height}</small>`}</button>`,
      )
      .join("");
    $("recordingWindows").innerHTML = `<div class="line"><strong>Record a window</strong>
      ${tool({ id: "closeWindows", glyph: "close", label: "Close window list" })}</div>
      ${followSwitch("followLive")}<div class="windowList">${list || "<small>No other windows available</small>"}</div>`;
    bindFollowSwitch("followLive");
    $("closeWindows").onclick = () => toggleRecordingWindows().catch(failure);
    for (const button of all("[data-window-choice]")) {
      button.onclick = () =>
        switchRecordingWindow({ target: windows[Number(button.dataset.windowChoice)], follow: false });
    }
  }
  updateNotesPanel();
  if (liveMode !== "window") await changeControls({ mode: "large", remember: false });
  updateWindowMenu();
}

if (typeof module !== "undefined") module.exports = { stableWindow };
