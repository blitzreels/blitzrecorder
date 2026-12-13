"use strict";

const phoneCamera = {
  status: null,
  preview: "",
  sequence: 0,
  signature: "",
  pageTimer: 0,
  lastScan: 0,
  extra: false,
  panel: "camera",
  direct: false,
  script: "",
  size: "regular",
  active: null,
  hudTimer: 0,
  marks: [],
  quality: true,
  update: 0,
  received: 0,
  error: "",
};
const isPhone = (value) => typeof value === "string" && value.startsWith("iphone:");
const phoneWait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
function phonePane() {
  return page() === "settings" && preferencesTab === "iPhone Camera" && $("phonePane");
}

async function phoneRequest(options) {
  const update = ++phoneCamera.update;
  const state = await engine({ command: "desktopPhone", ...options });
  if (update > phoneCamera.received) {
    phoneCamera.received = update;
    if (phoneCamera.status?.monitor?.id !== state.monitor?.id) {
      phoneCamera.preview = "";
      phoneCamera.sequence = 0;
    }
    if (state.monitor?.image) {
      phoneCamera.preview = state.monitor.image;
      phoneCamera.sequence = state.monitor.sequence;
      delete state.monitor.image;
    }
    phoneCamera.status = state;
  }
  return state;
}

function phoneDeviceList() {
  const state = phoneCamera.status;
  init.devices.camera = init.devices.camera.filter((device) => !isPhone(device.id));
  if (!state?.paired || !state.monitor?.ready) return;
  const { id, width, height } = state.monitor;
  for (const previous of [prefs.devices, prefs.lastDevices])
    if (isPhone(previous?.camera)) previous.camera = id;
  if (prefs.extraDevices?.camera)
    prefs.extraDevices.camera = prefs.extraDevices.camera.map((item) => (isPhone(item) ? id : item));
  init.devices.camera.push({ id, label: state.name + " · iPhone", width, height });
}

async function openPhoneSettings(extra) {
  if (recording || busy) return;
  phoneCamera.extra = extra;
  preferencesTab = "iPhone Camera";
  await settings();
}

function phoneWelcome(state) {
  const nearby = state.devices
    .map(({ name, route, address, id }) =>
      settingRow({
        title: name,
        detail: [route, address].filter(Boolean).join(" · "),
        body: `<button data-phone-pair="${esc(id)}" class="accent">${icon("phone")}Connect</button>`,
      }),
    )
    .join("");
  return `<div class="prefGroup">
    <div class="row phoneIntro"><img width="58" height="58" alt="" src="../CompanionAppIcon.png">
    <div class="column grow"><h2>A better camera. Right beside you.</h2>
    <small>Open BlitzRecorder Camera on your iPhone, on the same Wi-Fi. It shows up here with a Connect button.</small></div>
    <button id="phoneDownload">${icon("external")}Get iPhone app</button></div></div>
    <div class="prefGroup"><div class="line"><b>Nearby iPhones</b>
    <button id="phoneSearch" class="quiet" ${state.scanning ? "disabled" : ""}>${icon("refresh")}${state.scanning ? "Searching…" : "Search again"}</button></div>
    ${
      nearby ||
      `<div class="phoneWait column">${icon("phone")}<b>Waiting for your iPhone</b>
      <small>Keep the iPhone app open. Your device will appear here automatically.</small></div>`
    }</div>
    <details class="prefGroup" id="phoneDirect" ${phoneCamera.direct ? "open" : ""}>
      <summary>${icon("link")}Connect by address${icon("down")}</summary>
      <div class="column"><small>If discovery cannot find your iPhone, enter the address and port shown in its app.</small>
      <form class="row" id="phoneAddress"><label class="column grow">Address<input autocomplete="off" type="text" id="phoneHost" required placeholder="192.168.1.10" maxlength="15"></label>
      <label class="column">Port<input id="phonePort" type="number" min="1024" max="65535" value="47391" required></label>
      <button type="submit" class="accent">Connect${icon("arrow")}</button></form></div>
    </details>`;
}

function phonePairing(state) {
  const code = state.phase === "code";
  const title = code
    ? "Enter the code on your iPhone"
    : state.phase === "connecting"
      ? "Connecting…"
      : "Tap Connect on " + state.name;
  return `<div class="prefGroup"><div class="column phoneWait">${icon("phone")}<h2>${esc(title)}</h2>
    ${
      code
        ? `<form id="pairCode" class="row"><input id="phoneCode" inputmode="numeric" autocomplete="one-time-code" aria-label="Pairing code" required pattern="[0-9]{6}" maxlength="6" placeholder="000000">
    <button type="submit" class="accent">Connect</button></form>`
        : "<small>Keep BlitzRecorder Camera open. You only have to approve this computer once.</small>"
    }
    <button class="quiet" id="phoneDisconnect">Cancel</button></div></div>`;
}

function phoneActivePane(state) {
  const { monitor, endpoint } = state;
  const named = settingRow({
    title: state.name,
    detail: [endpoint.route, endpoint.address].filter(Boolean).join(" · "),
    body: `<button id="phoneDisconnect">Disconnect</button><button class="accent" id="phoneUse" ${monitor.ready ? "" : "disabled"}>
    ${icon("camera")}${phoneCamera.extra ? "Add iPhone" : "Use iPhone"}</button>`,
  });
  const pending = state.pending
    .map((clip) =>
      settingRow({
        title: clip.title,
        detail: clip.hasOriginal
          ? "Original saved on this computer"
          : clip.expected
            ? "Received " + Math.floor((100 * clip.received) / clip.expected) + "%"
            : "Waiting for iPhone clip",
        body: `<button data-phone-retry="${esc(clip.id)}">Finish import</button>`,
      }),
    )
    .join("");
  return `<div class="prefGroup">${named}</div>
    ${pending ? `<h3>Pending imports</h3><div class="prefGroup">${pending}</div>` : ""}
    <div class="phoneGrid"><div class="column">
      <div class="phonePreview"><img id="phonePreview" alt="Camera preview" hidden>
      <div id="phoneMissing" class="column phoneWait">${icon("phone")}<b>Waiting for video</b><small>Keep the iPhone app open.</small></div></div>
      <div class="line"><span>Camera preview</span><small id="phoneStats"></small></div>
      ${toggle({ id: "phoneQuality", label: "High-quality preview", on: phoneCamera.quality })}
      <h3>Teleprompter</h3><textarea rows="5" spellcheck="true" maxlength="14000" id="phoneScript"
      aria-label="Teleprompter script" placeholder="Paste your script to read it on your iPhone.">${esc(phoneCamera.script)}</textarea>
      ${segment({
        key: "phone-size",
        values: [
          { id: "compact", label: "Small" },
          { id: "regular", label: "Medium" },
          { id: "large", label: "Large" },
        ],
        value: phoneCamera.size,
      })}
    </div><div class="column" id="phoneSettings"></div></div>`;
}

async function applyPhoneChange(values) {
  phoneCamera.error = "";
  try {
    await phoneRequest(values);
  } catch (error) {
    phoneCamera.error = error.message;
  }
  renderPhone();
}

function phoneEvent({ id, run }) {
  if ($(id)) click({ id, run });
}

function renderPhone() {
  const host = phonePane();
  const state = phoneCamera.status;
  if (!host || !state) return;
  const type = state.paired
    ? "paired"
    : ["code", "connecting", "approval"].includes(state.phase)
      ? "pair"
      : "welcome";
  const key = JSON.stringify([
    type,
    state.phase,
    state.name,
    state.monitor?.id,
    state.devices.map((item) => item.id),
    !!state.capabilities,
    state.pending.map((item) => item.id),
  ]);
  if (key !== phoneCamera.signature) {
    const saved = {
      host: $("phoneHost")?.value,
      port: $("phonePort")?.value,
      focus: document.activeElement?.id,
    };
    phoneCamera.signature = key;
    host.innerHTML =
      `<p id="phoneError" role="alert"></p>` +
      (type === "paired"
        ? phoneActivePane(state)
        : type === "pair"
          ? phonePairing(state)
          : phoneWelcome(state));
    if ($("phoneDirect")) {
      $("phoneDirect").ontoggle = () => {
        if ($("phoneDirect")) phoneCamera.direct = $("phoneDirect").open;
      };
      $("phoneHost").value = saved.host || "";
      $("phonePort").value = saved.port || "47391";
      if (["phoneHost", "phonePort"].includes(saved.focus)) $(saved.focus).focus();
      $("phoneAddress").onsubmit = (event) => {
        event.preventDefault();
        applyPhoneChange({
          action: "connect",
          host: $("phoneHost").value,
          port: Number($("phonePort").value),
        });
      };
    }
    if ($("pairCode")) {
      $("phoneCode").focus();
      $("pairCode").onsubmit = (event) => {
        event.preventDefault();
        const code = $("phoneCode").value;
        $("phoneCode").value = "";
        applyPhoneChange({ action: "pair", code });
      };
    }
    phoneEvent({ id: "phoneSearch", run: () => applyPhoneChange({ action: "discover" }) });
    phoneEvent({ id: "phoneDownload", run: () => native({ cmd: "openCompanion" }) });
    phoneEvent({
      id: "phoneDisconnect",
      run: async () => {
        await applyPhoneChange({ action: "disconnect" });
        await applyPhoneChange({ action: "discover" });
      },
    });
    for (const button of all("[data-phone-pair]"))
      button.onclick = () => applyPhoneChange({ action: "connect", id: button.dataset.phonePair });
    for (const button of all("[data-phone-retry]"))
      button.onclick = () =>
        finishPhoneImport({ action: "retry", id: button.dataset.phoneRetry }).catch(failure);
    phoneEvent({ id: "phoneUse", run: usePhoneCamera });
    if (type === "paired") {
      drawPhoneControls($("phoneSettings"));
      $("phoneScript").oninput = (event) => {
        phoneCamera.script = event.target.value;
        clearTimeout(phoneCamera.scriptTimer);
        phoneCamera.scriptTimer = setTimeout(() => sendPhoneHUD().catch(failure), 220);
      };
      for (const button of all("[data-phone-size]"))
        button.onclick = () => {
          phoneCamera.size = button.dataset.phoneSize;
          for (const item of all("[data-phone-size]")) {
            item.classList.toggle("active", item === button);
            item.setAttribute("aria-pressed", item === button);
          }
          sendPhoneHUD().catch(failure);
        };
      phoneEvent({
        id: "phoneQuality",
        run: async () => {
          phoneCamera.quality = !phoneCamera.quality;
          $("phoneQuality").classList.toggle("on", phoneCamera.quality);
          $("phoneQuality").setAttribute("aria-checked", phoneCamera.quality);
          await sendPhoneHUD();
        },
      });
    }
  }
  const problem = phoneCamera.error || state.error || state.monitor?.warning || "";
  $("phoneError").hidden = !problem;
  $("phoneError").textContent = problem;
  if ($("phoneSearch")) {
    $("phoneSearch").disabled = state.scanning;
    $("phoneSearch").innerHTML = icon("refresh") + (state.scanning ? "Searching…" : "Search again");
  }
  const image = $("phonePreview");
  if (image && state.monitor) {
    const ready = state.monitor.ready;
    $("phoneUse").disabled = !ready || ["transferring", "processing"].includes(state.phase);
    $("phoneMissing").hidden = !!ready;
    image.hidden = !ready;
    if (ready && image.getAttribute("src") !== phoneCamera.preview) image.src = phoneCamera.preview;
    const power = state.telemetry?.batteryLevel;
    const info = [
      ready && `${state.monitor.width} × ${state.monitor.height}`,
      power >= 0 && power != null && `${Math.round(power * 100)}% battery`,
      state.telemetry?.thermalState &&
        !["nominal", "normal"].includes(state.telemetry.thermalState) &&
        state.telemetry.thermalState,
    ];
    $("phoneStats").textContent = info.filter(Boolean).join(" · ");
  }
}

async function refreshPhonePage() {
  clearTimeout(phoneCamera.pageTimer);
  const host = phonePane();
  if (!host) return;
  const state = phoneCamera.status;
  const search =
    (!state || ["disconnected", "error"].includes(state.phase)) &&
    !state?.paired &&
    !state?.scanning &&
    Date.now() - phoneCamera.lastScan > 6500;
  if (search) phoneCamera.lastScan = Date.now();
  await phoneRequest({ action: search ? "discover" : "state", sequence: phoneCamera.sequence });
  if (phonePane() !== host) return;
  renderPhone();
  phoneCamera.pageTimer = setTimeout(
    () => refreshPhonePage().catch(failure),
    phoneCamera.status.paired ? 120 : 400,
  );
}

function showPhonePage() {
  phoneCamera.signature = "";
  phoneCamera.error = "";
  phoneCamera.lastScan = 0;
  refreshPhonePage().catch(failure);
}

async function usePhoneCamera() {
  const state = await phoneRequest({ action: "state" });
  if (!state.paired || !state.monitor?.ready) throw Error("Wait for the camera preview on your iPhone.");
  const camera = state.monitor.id;
  const devices = (prefs.devices ||= {});
  const extras = (prefs.extraDevices ||= {});
  const others = (extras.camera || []).filter((value) => !isPhone(value));
  if (phoneCamera.extra && devices.camera && !isPhone(devices.camera)) extras.camera = [...others, camera];
  else {
    extras.camera = others;
    devices.camera = camera;
    (prefs.lastDevices ||= {}).camera = camera;
    if (prefs.scene && !prefs.scene.cameraEnabled) delete prefs.scene;
  }
  phoneCamera.extra = false;
  storePrefs();
  await sendPhoneHUD();
  await newRecording();
}
