"use strict";

const phoneNames = {
  wide: "Wide",
  ultraWide: "Ultra Wide",
  telephoto: "Telephoto",
  frontWide: "Front",
  auto: "Auto",
  automatic: "Auto",
  continuousAuto: "Auto",
  locked: "Locked",
  manual: "Manual",
  highEfficiency: "HEVC",
  proRes422: "ProRes",
  off: "Off",
  standard: "Standard",
  cinematic: "Cinematic",
  cinematicExtendedEnhanced: "Cinematic Enhanced",
  appleLog: "Apple Log",
  appleLog2: "Apple Log 2",
};

function drawPhoneControls(host) {
  const snapshot = phoneCamera.status;
  if (!snapshot?.paired || !snapshot.capabilities) {
    host.innerHTML = "<small>Keep the iPhone app open and paired.</small>";
    return;
  }
  const model = snapshot.capabilities,
    s = snapshot.settings;
  const lens = model.lensCapabilities.find((item) => item.lens === s.lens) || model;
  const rows = [],
    handlers = [];
  const id = (key) => "phone_" + key;
  function select({ key, title, values, selected = s[key], locked = false }) {
    if (!values.length) return;
    const valuesForMenu = values.map((entry) =>
      typeof entry === "object" ? entry : { id: entry, label: phoneNames[entry] || entry },
    );
    const body = picker({ id: id(key), label: title, values: valuesForMenu, value: selected });
    rows.push(settingRow({ title, body }));
    handlers.push(() => {
      const field = host.querySelector("#" + id(key));
      field.disabled = locked || valuesForMenu.length === 1;
      field.onchange = () =>
        change({ [key]: typeof s[key] === "number" ? Number(field.value) : field.value });
    });
  }
  function range({ key, title, min, max, step, value = s[key], unit = "" }) {
    if (min == null || max == null || !(min < max)) return;
    const initial = clamp({ value: value ?? min, min, max });
    rows.push(`<div>${slider({ id: id(key), label: title, value: initial, min, max, step, unit })}</div>`);
    handlers.push(() => {
      const field = host.querySelector("#" + id(key));
      field.onchange = () => change({ [key]: Number(field.value) });
    });
  }
  function choice({ key, title }) {
    rows.push(preferenceToggle({ id: id(key), title, detail: "", checked: s[key] }));
    handlers.push(() => {
      host.querySelector("#" + id(key)).onclick = () => change({ [key]: !s[key] });
    });
  }
  function mode({ key, title, lock, manual }) {
    const values = ["continuousAuto"];
    if (lock) values.push("locked");
    if (manual) values.push("manual");
    select({ key, title, values });
  }
  const cinematic = s.cinematicVideoEnabled;
  if (phoneCamera.panel === "camera") {
    select({ key: "lens", title: "Lens", values: model.supportedLenses, locked: cinematic });
    const profiles = lens.supportedCaptureProfiles;
    select({
      key: "captureProfileID",
      title: "Recording format",
      values: [...new Set(["automatic", ...profiles.map(({ id }) => id)])],
      locked: cinematic,
    });
    const profile = profiles.find((item) => item.id === s.captureProfileID);
    const formats = lens.supportedFormats.filter(
      (item) => !profile?.supportedFormatIDs?.length || profile.supportedFormatIDs.includes(item.id),
    );
    const format = formats.find((item) => item.id === s.formatID) || formats[0];
    const entries = formats.map((item) => ({
      id: item.id,
      label: `${item.width} × ${item.height} · ${Math.max(...item.frameRates)} fps`,
    }));
    select({ key: "formatID", title: "Resolution", values: entries, locked: cinematic });
    if (format) {
      select({ key: "colorMode", title: "Color", values: format.colorModes, locked: cinematic });
      const pairs = format.colorModeFrameRates;
      const index = Array.isArray(pairs) ? pairs.indexOf(s.colorMode) : -1;
      const fps = index < 0 ? format.frameRates : pairs[index + 1];
      select({
        key: "frameRate",
        title: "Frame rate",
        values: fps.map((rate) => ({ id: rate, label: rate + " fps" })),
        locked: cinematic,
      });
    }
    choice({ key: "usesAutomaticRotation", title: "Auto-rotate" });
    if (!s.usesAutomaticRotation)
      select({
        key: "rotationDegrees",
        title: "Orientation",
        values: model.supportedRotationDegrees.map((item) => ({ id: item, label: item + "°" })),
      });
    if (lens.supportsCinematicVideo) {
      choice({ key: "cinematicVideoEnabled", title: "Cinematic" });
      if (cinematic)
        range({
          key: "cinematicAperture",
          title: "Aperture",
          min: lens.minimumCinematicAperture,
          max: lens.maximumCinematicAperture,
          step: 0.1,
          value: s.cinematicAperture ?? lens.defaultCinematicAperture,
        });
    }
    if (format?.supportsStabilization)
      select({
        key: "stabilizationMode",
        title: "Stabilization",
        values: lens.supportedStabilizationModes,
        locked: cinematic,
      });
  } else {
    mode({
      key: "focusMode",
      title: "Focus",
      lock: lens.supportsFocusLock,
      manual: lens.supportsManualFocus,
    });
    if (s.focusMode === "manual")
      range({ key: "focusPosition", title: "Lens position", min: 0, max: 1, step: 0.01 });
    mode({
      key: "exposureMode",
      title: "Exposure",
      lock: lens.supportsExposureLock,
      manual: lens.supportsManualExposure,
    });
    if (s.exposureMode === "manual") {
      range({ key: "iso", title: "ISO", min: lens.minimumISO, max: lens.maximumISO, step: 1 });
      const slow = Math.max(1, Math.ceil(1 / Math.min(lens.maximumShutterDurationSeconds, 1 / s.frameRate)));
      const fast = Math.floor(1 / lens.minimumShutterDurationSeconds);
      const values = [
        ...new Set([
          slow,
          30,
          48,
          50,
          60,
          90,
          100,
          120,
          125,
          180,
          200,
          250,
          500,
          1000,
          2000,
          4000,
          8000,
          fast,
        ]),
      ]
        .filter((rate) => rate >= slow && rate <= fast && Number.isFinite(rate))
        .map((rate) => ({ id: 1 / rate, label: `1/${rate} s` }));
      if (s.shutterDurationSeconds && !values.some((entry) => entry.id === s.shutterDurationSeconds))
        values.unshift({
          id: s.shutterDurationSeconds,
          label: `1/${Math.round(1 / s.shutterDurationSeconds)} s`,
        });
      select({ key: "shutterDurationSeconds", title: "Shutter speed", values });
    } else
      range({
        key: "exposureBias",
        title: "Brightness",
        min: lens.minimumExposureBias,
        max: lens.maximumExposureBias,
        step: 0.1,
        unit: " EV",
      });
    mode({
      key: "whiteBalanceMode",
      title: "White balance",
      lock: lens.supportsWhiteBalanceLock,
      manual: lens.supportsManualWhiteBalance,
    });
    if (s.whiteBalanceMode === "manual") {
      range({
        key: "whiteBalanceTemperature",
        title: "Temperature",
        min: 2500,
        max: 10000,
        step: 50,
        unit: " K",
      });
      range({ key: "whiteBalanceTint", title: "Tint", min: -150, max: 150, step: 1 });
    }
  }
  const navigation = segment({
    key: "phone-panel",
    value: phoneCamera.panel,
    values: [
      { id: "camera", label: "Camera" },
      { id: "advanced", label: "Advanced" },
    ],
  });
  host.innerHTML = `${navigation}<fieldset class="prefGroup">${rows.join("")}</fieldset>`;
  async function change(values) {
    host.querySelector("fieldset").disabled = true;
    try {
      const proposed = { ...s, ...values };
      if (values.lens || values.captureProfileID) delete proposed.formatID;
      const selectedFormat = lens.supportedFormats.find((item) => item.id === values.formatID);
      if (selectedFormat && !selectedFormat.frameRates.includes(proposed.frameRate))
        proposed.frameRate = selectedFormat.frameRates[0];
      if (values.shutterDurationSeconds)
        proposed.shutterDurationSeconds = Number(values.shutterDurationSeconds);
      await phoneRequest({ action: "settings", settings: proposed });
      if (page() === "capture") preview();
    } catch (error) {
      failure(error);
    } finally {
      if (host.isConnected) drawPhoneControls(host);
    }
  }
  for (const handler of handlers) handler();
  for (const button of host.querySelectorAll("[data-phone-panel]"))
    button.onclick = () => {
      phoneCamera.panel = button.dataset.phonePanel;
      drawPhoneControls(host);
    };
}
