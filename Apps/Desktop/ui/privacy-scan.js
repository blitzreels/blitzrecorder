"use strict";

const findingKinds = {
  email: "Email",
  phone: "Phone number",
  card: "Card number",
  iban: "Bank account",
  secret: "Key or password",
};
let privacyEngine,
  scanSession,
  scanPage = 0;

function loadPrivacyEngine() {
  if (!privacyEngine)
    privacyEngine = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "privacy-engine.js";
      script.onload = () => resolve(window.privacyWorkerSource);
      script.onerror = () =>
        reject(Error("The text recognition files are missing. Reinstall BlitzRecorder to restore them."));
      document.head.append(script);
    });
  return privacyEngine;
}

function privacyStep(stage) {
  if (windowsHost && init.smoke && init.recoveryTest) send({ nativeCommand: "scanStep", stage });
}

function privacyImage({ image, signal }) {
  return new Promise((resolve, reject) => {
    const frame = new Image();
    const abort = () => finish("Scan canceled.");
    if (signal.aborted) return reject(Error("Scan canceled."));
    signal.addEventListener("abort", abort, { once: true });
    const timer = setTimeout(() => finish("The frame took too long to open. Try scanning again."), 15000);
    function finish(error) {
      clearTimeout(timer);
      signal.removeEventListener("abort", abort);
      frame.onload = frame.onerror = null;
      if (error) reject(Error(error));
      else resolve(frame);
    }
    frame.onload = () => finish();
    frame.onerror = () => finish("Couldn’t load the screen image. Try scanning again.");
    frame.src = image;
  });
}

function readPrivacyWorker({ worker, pixels, signal, readScreen = false }) {
  return new Promise((resolve, reject) => {
    const abort = () => finish({ error: "Scan canceled." });
    if (signal.aborted) return reject(Error("Scan canceled."));
    signal.addEventListener("abort", abort, { once: true });
    const timer = setTimeout(
      () => finish({ error: "This frame took too long to scan. Try covering it by hand." }),
      120000,
    );
    function finish(data) {
      clearTimeout(timer);
      worker.onmessage = worker.onerror = worker.onmessageerror = null;
      signal.removeEventListener("abort", abort);
      if (data.error) reject(Error(data.error));
      else resolve(data);
    }
    worker.onmessage = ({ data }) => finish(data);
    worker.onerror = worker.onmessageerror = () =>
      finish({ error: "Couldn’t run text recognition on this device." });
    if (pixels) worker.postMessage(readScreen ? { glance: pixels } : pixels, [pixels.data.buffer]);
  });
}

async function startRecognition(signal) {
  const script = await loadPrivacyEngine();
  if (signal.aborted) throw Error("Scan canceled.");
  const url = URL.createObjectURL(new Blob([script], { type: "text/javascript" }));
  let worker;
  try {
    worker = new Worker(url);
    await readPrivacyWorker({ worker, pixels: null, signal });
    return worker;
  } catch (error) {
    worker?.terminate();
    throw error;
  } finally {
    URL.revokeObjectURL(url);
  }
}

function screenReader({ signal, worker }) {
  const surface = document.createElement("canvas");
  const ctx = surface.getContext("2d", { willReadFrequently: true });
  const sample = document.createElement("canvas");
  sample.width = 256;
  sample.height = 144;
  const thumb = sample.getContext("2d", { willReadFrequently: true });
  let previous,
    hits = [];
  return async (time) => {
    const { image } = await native({ cmd: "sourceFrame", track: "screen", ...project(), timeSec: time });
    if (signal.aborted) throw Error("Scan canceled.");
    privacyStep("Received");
    const frame = await privacyImage({ image, signal });
    thumb.drawImage(frame, 0, 0, sample.width, sample.height);
    const patch = thumb.getImageData(0, 0, sample.width, sample.height).data;
    if (previous && !patch.some((value, index) => Math.abs(value - previous[index]) > 12)) return hits;
    previous = patch;
    surface.width = frame.naturalWidth;
    surface.height = frame.naturalHeight;
    ctx.drawImage(frame, 0, 0);
    const pixels = ctx.getImageData(0, 0, surface.width, surface.height);
    privacyStep("Recognizing");
    const result = await readPrivacyWorker({ worker, pixels, signal });
    privacyStep("Recognized");
    hits = result.areas;
    return hits;
  };
}

function stopPrivacyScan() {
  scanSession?.controller.abort();
  scanSession = undefined;
  scanPage = 0;
}

async function scanScreen() {
  if (!has("screen") || !privacyTab() || busy) return;
  const token = opening;
  if (playing) await togglePlay();
  if (token !== opening || !privacyTab()) return;
  stopPrivacyScan();
  clearMaskGesture();
  const controller = new AbortController();
  const session = { controller, progress: 0, items: [], running: true };
  scanSession = session;
  inspector();
  let worker;
  try {
    const signal = controller.signal;
    worker = await startRecognition(signal);
    const read = screenReader({ signal, worker });
    const length = Math.min(duration, playback.inputs.screen?.duration || duration);
    const interval = duration > 1200 ? 2 : 1;
    let active = [];
    for (let i = 0; i < Math.max(1, Math.ceil(length / interval)); i++) {
      if (signal.aborted) return;
      const time = i * interval;
      const areas = await read(Math.min(time, Math.max(0, length - 0.05)));
      if (signal.aborted) return;
      active = collectFindings({ active, areas, time, interval, duration: length, items: session.items });
      session.progress = Math.min(1, (time + interval) / length);
      if ($("scanProgress")) {
        $("scanProgress").value = session.progress;
        $("scanLabel").textContent = `Scanning ${Math.floor(100 * session.progress)}%`;
      }
    }
  } catch (error) {
    session.error = error.message;
  } finally {
    worker?.terminate();
    if (scanSession === session) {
      session.running = false;
      if (privacyTab()) inspector();
    }
  }
}

function reviewFindings() {
  return (scanSession?.items || []).filter(
    (area) => !area.ignored && !findingCovered({ masks: edit.extras.masks, area, duration }),
  );
}
function scanPanel() {
  if (!has("screen")) return "";
  const heading = "<h3>Find private info</h3>";
  if (!scanSession)
    return (
      heading +
      `<p>Check for emails, phone numbers, card numbers and keys. Runs on this device.</p><button id="scanVideo">Scan video</button>`
    );
  if (scanSession.running)
    return (
      heading +
      `<div class="line"><strong id="scanLabel" class="grow">${scanSession.progress ? `Scanning ${Math.floor(100 * scanSession.progress)}%` : "Getting ready…"}</strong><button class="quiet" id="cancelScan">Cancel</button></div><progress id="scanProgress" max="1" value="${scanSession.progress}"></progress>`
    );
  const again = '<button class="quiet" id="scanVideo">Scan again</button>';
  if (scanSession.error) return heading + `<p>${esc(scanSession.error)}</p>${again}`;
  const remaining = reviewFindings();
  const size = 5;
  scanPage = Math.min(scanPage, Math.max(0, Math.ceil(remaining.length / size) - 1));
  const title = remaining.length
    ? `${remaining.length} ${remaining.length === 1 ? "thing" : "things"} to check`
    : scanSession.items.length
      ? "Review complete"
      : "No matches found";
  return (
    heading +
    `<div class="line"><strong class="grow">${title}</strong>${again}${remaining.length ? '<button id="hideAll">Hide all</button>' : ""}</div>
    ${remaining
      .slice(scanPage * size, scanPage * size + size)
      .map(
        (item, i) => `<div class="line maskRow">
      <button class="grow" data-reveal-finding="${i + size * scanPage}"><span class="column"><strong>${findingKinds[item.kind]}</strong>
        <small>${precise(item.start)} – ${precise(item.end)}</small></span></button>
      <button data-hide-finding="${i + size * scanPage}">Hide</button><button class="quiet" data-ignore-finding="${i + size * scanPage}">Ignore</button>
    </div>`,
      )
      .join("")}
    ${remaining.length > size ? `<div class="line"><button id="earlierFindings" ${!scanPage ? "disabled" : ""}>Previous</button>${scanPage + 1} / ${Math.ceil(remaining.length / size)}<button id="laterFindings" ${(scanPage + 1) * size >= remaining.length ? "disabled" : ""}>Next</button></div>` : ""}
    <small>Review your video before sharing. A scan can miss brief or hard-to-read text.</small>`
  );
}

function protectFindings(items) {
  const masks = items.map(({ x, y, width, height, start, end }) => ({
    id: crypto.randomUUID(),
    source: "screen",
    style: "cover",
    x,
    y,
    width,
    height,
    start,
    end,
  }));
  if (!masks.length) return;
  clearMaskGesture();
  selectedMask = masks[0].id;
  change(() => edit.extras.masks.push(...masks));
  inspector();
  if (!maskVisible(masks[0])) seek(masks[0].start + 0.01).catch(failure);
}
function bindScan() {
  if ($("scanVideo")) click({ id: "scanVideo", run: scanScreen });
  if ($("cancelScan"))
    click({
      id: "cancelScan",
      run: () => {
        stopPrivacyScan();
        inspector();
      },
    });
  if (!$("hideAll")) return;
  const items = reviewFindings();
  click({ id: "hideAll", run: () => protectFindings(items) });
  if ($("earlierFindings")) {
    click({
      id: "earlierFindings",
      run: () => {
        scanPage--;
        inspector();
      },
    });
    click({
      id: "laterFindings",
      run: () => {
        scanPage++;
        inspector();
      },
    });
  }
  for (const button of all("[data-hide-finding]"))
    button.onclick = () => protectFindings([items[button.dataset.hideFinding]]);
  for (const button of all("[data-ignore-finding]"))
    button.onclick = () => {
      items[button.dataset.ignoreFinding].ignored = true;
      inspector();
    };
  for (const button of all("[data-reveal-finding]"))
    button.onclick = async () => {
      const item = items[button.dataset.revealFinding];
      try {
        if (playing) await togglePlay();
        clearMaskGesture();
        selectedMask = null;
        await seek(Math.min(item.end, item.start + 0.05));
        inspector();
      } catch (error) {
        failure(error);
      }
    };
}
