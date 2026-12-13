"use strict";

function selectedPhone() {
  const sources = [capture.camera, ...secondaryInputs("camera")];
  const index = sources.findIndex(isPhone);
  if (index < 0) return null;
  return { camera: sources[index], angle: index + 1 };
}

async function sendPhoneHUD() {
  if (!phoneCamera.status?.paired) return;
  const muted = !capture?.mic || edit?.extras?.microphoneVolume === 0;
  const peak = recording && !paused && !muted ? clamp({ value: phoneCamera.peak || 0, min: 0, max: 1 }) : 0;
  const hud = {
    isRecording: !!phoneCamera.active && recording,
    isPaused: recording && paused,
    micLevel: peak,
    isMicMuted: muted,
    isMicClipping: peak >= 0.94,
    highQualityMonitor: phoneCamera.quality,
  };
  if (phoneCamera.script.trim()) {
    hud.teleprompterText = phoneCamera.script;
    hud.teleprompterSize = phoneCamera.size;
  }
  if (page() === "capture" && edit?.scene) {
    const secondary = selectedPhone()?.angle === edit.extras.secondCameraAngle;
    const prefix = secondary ? "secondCamera" : "camera";
    const amount = edit.scene[prefix + "CropAmount"];
    const position = edit.scene[prefix + "CropPosition"] || { x: 0, y: 0 };
    if (amount && (amount.x > 0.01 || amount.y > 0.01)) {
      hud.cropRect = cropRect({
        base: { width: 1, height: 1 },
        amount: { x: Math.min(amount.x, 0.75), y: Math.min(amount.y, 0.75) },
        position,
      });
    }
  }
  return phoneRequest({ action: "hud", hud, consume: !!phoneCamera.active });
}

async function recordingPhoneHUD() {
  const session = phoneCamera.active;
  if (!session || !recording) return;
  try {
    const status = (await sendPhoneHUD()) || (await phoneRequest({ action: "state" }));
    if (session !== phoneCamera.active || !recording) return;
    if (status.phase === "error" || status.phase === "stopped") {
      notify("iPhone stopped. The other tracks are still recording.");
      return;
    }
    for (const action of status.actions || []) {
      if (action === "togglePause") $("pause")?.click();
      if (action === "markMoment") {
        phoneCamera.marks.push(recordedSeconds);
        notify("Moment marked at " + timecode(recordedSeconds));
      }
    }
    phoneCamera.hudTimer = setTimeout(() => recordingPhoneHUD(), 250);
  } catch (error) {
    notify(error.message);
  }
}

async function waitForPhone(target) {
  const until = Date.now() + 25000;
  while (Date.now() < until) {
    const state = await phoneRequest({ action: "state" });
    if (state.phase === target) return state;
    if (state.phase === "error" || !state.paired) throw Error(state.error || "Reconnect your iPhone.");
    await phoneWait(80);
  }
  throw Error("Your iPhone did not start recording. Check its storage and camera permission.");
}

async function startDesktopCapture() {
  const camera = selectedPhone();
  const options = { cmd: "startRecording", ...capturePayload(), minimize: preferredControls() === "hidden" };
  phoneCamera.marks = [];
  if (!camera) return native(options);
  let started = false;
  try {
    $("dock").textContent = "Getting iPhone ready…";
    await sendPhoneHUD();
    await phoneRequest({ action: "prepare" });
    await waitForPhone("prepared");
    await phoneRequest({ action: "start" });
    await waitForPhone("recording");
    const result = await native(options);
    started = true;
    const { time } = await native({ cmd: "recordingPosition" });
    await phoneRequest({
      action: "bind",
      ...camera,
      directory: result.takeDir,
      elapsed: time,
      fps: capture.fps,
    });
    phoneCamera.active = camera;
    return result;
  } catch (error) {
    if (started) await native({ cmd: "stopRecording" }).catch(() => {});
    await phoneRequest({ action: "cancel" }).catch(() => {});
    throw error;
  }
}

async function finishPhoneImport(request) {
  let state = await phoneRequest(request);
  let skip = false;
  const started = Date.now();
  modal(`<div class="stack" id="phoneProgress"><h2>Importing iPhone video</h2>
   <p role="status" id="phoneTransferStatus">Waiting for the iPhone to finish saving…</p>
   <progress aria-label="Importing iPhone video" max="1"></progress>
   <div class="actions"><button id="phoneLater">Use preview for now</button></div></div>`);
  $("phoneLater").onclick = () => {
    skip = true;
  };
  const guard = (event) => event.preventDefault();
  $("sheet").addEventListener("cancel", guard);
  try {
    while (state.phase !== "imported") {
      if (state.phase === "error" || state.phase === "disconnected")
        throw Error(state.error || "iPhone disconnected.");
      const processing = state.phase === "processing";
      const progress = $("phoneProgress")?.querySelector("progress");
      const canSkip = !processing && !state.bound;
      if ($("phoneLater")) $("phoneLater").disabled = !canSkip;
      if (processing) {
        progress?.removeAttribute("value");
        if ($("phoneTransferStatus"))
          $("phoneTransferStatus").textContent = "Verifying the original and syncing video…";
      } else if (state.expected > 0 && progress) {
        progress.value = Math.min(1, state.received / state.expected);
        $("phoneTransferStatus").textContent =
          `${Math.floor(100 * progress.value)}% · ${(state.received / 1e6).toFixed(1)} of ${(state.expected / 1e6).toFixed(1)} MB`;
      }
      if (
        canSkip &&
        (skip ||
          !$("sheet").open ||
          (["stopped", "stopping"].includes(state.phase) && Date.now() - started > 60000))
      ) {
        await phoneRequest({ action: "cancel" });
        notify("Preview saved. Reconnect in iPhone Camera settings to finish the import.");
        return false;
      }
      await phoneWait(160);
      state = await phoneRequest({ action: "state" });
    }
    notify("Full-resolution iPhone video imported.");
    return true;
  } finally {
    $("sheet").removeEventListener("cancel", guard);
    if ($("phoneProgress")) $("sheet").close();
    if (phonePane()) showPhonePage();
  }
}

async function stopDesktopCapture() {
  const phone = phoneCamera.active;
  clearTimeout(phoneCamera.hudTimer);
  phoneCamera.active = null;
  try {
    return await native({ cmd: "stopRecording" });
  } finally {
    if (phone) {
      await finishPhoneImport({ action: "stop" }).catch((error) => {
        notify(error.message + " Reconnect in iPhone Camera settings to finish importing.");
      });
      await sendPhoneHUD().catch(() => {});
    }
  }
}
