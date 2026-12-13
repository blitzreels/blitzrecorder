"use strict";

let liveCall;
const listensLive = () => prefs.liveNotes !== false && !!(capture.mic || capture.systemAudio);
const readsLiveScreen = () => prefs.liveNotes !== false && prefs.readsScreen === true && !!capture.screen;
const showsLiveNotes = (mode) => mode !== "discreet" && mode !== "hidden" && !!liveCall?.shown;

function callState(directory) {
  return {
    directory,
    state: {},
    stopped: false,
    lastAudio: -1,
    lastScreen: -10,
    abort: new AbortController(),
  };
}

async function liveRequest({ call, action, ...details }) {
  const update = await engine({
    command: "liveNotes",
    action,
    directory: call.directory,
    revision: details.complete ? "" : call.state.revision,
    ...details,
  });
  const doc = update.document || call.state.document;
  call.state = { ...update, document: doc };
  if (call.render && !call.stopped) call.render();
  return call.state;
}

function ensureLiveCall(call) {
  if (!call.started) {
    call.started = liveRequest({
      call,
      action: "start",
      listens: listensLive(),
      readsScreen: readsLiveScreen(),
      vocabulary: prefs.speechVocabulary || "",
      language: prefs.speechLanguage || "auto",
    });
  }
  return call.started;
}

async function startCallNotes({ takeDir }) {
  liveCall = callState(takeDir);
  liveCall.shown = !!prefs.showLiveNotes && (listensLive() || readsLiveScreen());
  if (listensLive() || readsLiveScreen()) {
    try {
      await ensureLiveCall(liveCall);
    } catch (error) {
      liveCall.error = error.message;
      notify(error.message);
    }
  }
}

async function readCallScreen(call) {
  const signal = call.abort.signal;
  const { jpeg, time } = await native({ cmd: "liveScreen" });
  if (!jpeg || signal.aborted || paused) return;
  if (!call.worker) call.worker = await startRecognition(signal);
  const frame = await privacyImage({ image: "data:image/jpeg;base64," + jpeg, signal });
  const surface = document.createElement("canvas");
  surface.width = frame.naturalWidth;
  surface.height = frame.naturalHeight;
  const ctx = surface.getContext("2d");
  ctx.drawImage(frame, 0, 0);
  const pixels = ctx.getImageData(0, 0, surface.width, surface.height);
  const result = await readPrivacyWorker({ worker: call.worker, pixels, signal, readScreen: true });
  if (signal.aborted || paused || !result.text) return;
  await liveRequest({
    call,
    action: "glance",
    time,
    text: result.text,
    window: capturePayload().display?.label || "",
  });
}

function updateLiveCall(time) {
  const call = liveCall;
  if (!call?.started || call.stopped || call.error || paused) return;
  if (!call.drain && call.state.listens && time - call.lastAudio >= 1.15) {
    call.lastAudio = time;
    call.drain = native({ cmd: "liveAudio" })
      .catch((error) => {
        call.error = error.message;
        notify(error.message);
      })
      .finally(() => (call.drain = null));
  }
  if (!call.reading && call.state.readsScreen && time - call.lastScreen >= 12) {
    call.lastScreen = time;
    call.reading = readCallScreen(call)
      .catch((error) => {
        if (call.stopped) return;
        call.worker?.terminate();
        call.worker = null;
        if (!call.failedScreen) notify(error.message);
        call.failedScreen = true;
      })
      .finally(() => (call.reading = null));
  }
}

async function markLiveMoment() {
  const call = liveCall;
  if (!call || call.stopped || !recording || paused || call.marking) return;
  const time = recordedSeconds;
  call.marking = (async () => {
    await ensureLiveCall(call);
    const marked = call.state.document?.marks || [];
    const screenshot = call.state.readsScreen ? await native({ cmd: "liveScreen" }).catch(() => null) : null;
    const updated = await liveRequest({ call, action: "mark", time, image: screenshot?.jpeg });
    const label = updated.document.marks.length > marked.length ? "Marked at " : "Already marked at ";
    notify(label + timecode(time));
    $("toast").dataset.success = "true";
  })();
  try {
    await call.marking;
  } finally {
    call.marking = null;
  }
}

async function endCallNotes() {
  const call = liveCall;
  liveCall = null;
  if (!call) return;
  call.stopped = true;
  call.abort.abort();
  call.worker?.terminate();
  clearTimeout(call.timer);
  await call.marking?.catch(() => {});
  await call.drain;
  if (call.started) {
    try {
      await native({ cmd: "liveAudio" });
    } finally {
      if (call.state.document) await liveRequest({ call, action: "end" });
    }
  }
}

function updateNotesPanel() {
  const panel = $("livePanel");
  if (!panel) return;
  panel.hidden = !showsLiveNotes(liveMode);
  if (!liveCall) return;
  if ($("showLiveNotes")) {
    $("showLiveNotes").classList.toggle("on", !panel.hidden);
    $("showLiveNotes").setAttribute("aria-pressed", String(!panel.hidden));
  }
  if (!panel.hidden && !panel.childElementCount) {
    mountCallNotes({ call: liveCall, target: panel, tab: "Transcript" });
  }
  if (panel.hidden) {
    clearTimeout(liveCall.timer);
    liveCall.render = null;
    panel.replaceChildren();
  }
}

async function toggleCallNotes() {
  const call = liveCall;
  if (!call || !recording || call.stopped) return;
  await ensureLiveCall(call);
  call.shown = !showsLiveNotes(liveMode);
  if (call.shown && windowWatch) {
    windowWatch.menu = false;
    updateWindowMenu();
  }
  const mode = liveMode === "window" ? "window" : "large";
  if (mode === "large") await changeControls({ mode, remember: false });
  updateNotesPanel();
  prefs.showLiveNotes = call.shown;
  storePrefs();
}

async function loadNotesModel(request) {
  const group = $("notesModelList");
  if (!group || page() !== "settings") return;
  const result = await engine({ command: "notesModel", model: "localNotes", ...request });
  if (group !== $("notesModelList")) return;
  const model = result.models[0];
  const action = model.received != null ? "cancel" : model.installed || model.damaged ? "remove" : "install";
  const label =
    action === "install" ? "Download " + modelLabel(model) : action === "cancel" ? "Cancel" : "Remove";
  const detail =
    model.error ||
    (model.received != null
      ? model.checking
        ? "Checking file…"
        : "Downloading " + Math.floor((100 * model.received) / model.bytes) + "%"
      : model.installed
        ? "Installed on this device"
        : "Optional download from Hugging Face for summaries and questions.");
  group.innerHTML = `<div class="line"><div class="column grow"><b>Notes model · ${esc(model.name)}</b>
    <small role="status">${esc(detail)}</small></div>
    <button id="manageNotesModel" class="${action === "install" ? "accent" : ""}">${label}</button></div>`;
  click({ id: "manageNotesModel", run: () => loadNotesModel({ action }) });
  if (model.received != null) {
    setTimeout(() => {
      if (group === $("notesModelList")) loadNotesModel({ action: "list" }).catch(failure);
    }, 750);
  }
}
