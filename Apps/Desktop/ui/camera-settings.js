const hardwareSections = {
  Framing: { zoom: "Zoom", pan: "Pan", tilt: "Tilt", roll: "Roll" },
  Focus: { autoFocus: "Auto focus", focus: "Focus" },
  Exposure: { autoExposure: "Auto exposure", exposure: "Exposure", gain: "Gain" },
  "White balance": { autoWhiteBalance: "Auto white balance", whiteBalance: "Temperature" },
  Image: { brightness: "Brightness", contrast: "Contrast", saturation: "Saturation", sharpness: "Sharpness" },
};

function cameraDisclosure(index) {
  return `<details class="cameraSettings" data-hardware="${index}">
    <summary>${icon("down")}Camera settings</summary>
    <div class="column"></div></details>`;
}

function bindCameraSettings() {
  const sources = [capture.camera, ...secondaryInputs("camera")];
  all("[data-hardware]").forEach((details) => {
    const deviceId = sources[Number(details.dataset.hardware)];
    const container = details.querySelector(".column");
    details.ontoggle = () => {
      if (!details.open || !deviceId || !details.isConnected) return;
      if (isPhone(deviceId)) {
        drawPhoneControls(container);
        return;
      }
      cameraPanel({
        container,
        request: (change) => native({ cmd: "cameraControls", deviceId, fps: capture.fps, ...change }),
      });
    };
  });
}

async function cameraPanel({ container, request }) {
  const position = ["pan", "tilt", "roll"];
  const old = container.querySelector("fieldset");
  if (old?.disabled) return;
  if (!old) container.innerHTML = "<small>Reading camera settings…</small>";
  let current;
  async function send(changes) {
    const form = container.querySelector("fieldset");
    if (form) form.disabled = true;
    try {
      for (const change of changes) {
        if (!container.isConnected) return;
        current = await request(change);
      }
      if (!container.isConnected) return;
      draw();
    } catch (error) {
      container.innerHTML = `<small role="alert">${esc(error.message || String(error))}</small>
        <button class="quiet">${icon("refresh")}Refresh settings</button>`;
      container.querySelector("button").onclick = () => send([{}]);
    }
  }

  function draw() {
    const { controls, width, height } = current;
    const rows = new Map(controls.map((row) => [row.key, row]));
    const header = width && height ? `<small>${width} × ${height} recording</small>` : "";
    const groups = Object.entries(hardwareSections)
      .map(([title, labels]) => {
        const fields = Object.keys(labels)
          .filter((key) => rows.has(key))
          .map((key) => {
            const row = rows.get(key);
            const id = "usb-" + container.parentElement.dataset.hardware + "-" + key;
            const label = labels[key];
            const input = key.startsWith("auto")
              ? toggle({ id, label, on: row.value !== 0 })
              : slider({ ...row, label, id });
            return `<div data-setting="${key}">${input}</div>`;
          });
        return fields.length ? `<section class="column"><b>${title}</b>${fields.join("")}</section>` : "";
      })
      .join("");
    const resets = controls
      .filter(
        ({ key, locked, value, initial, min, max, step }) =>
          !position.includes(key) &&
          !locked &&
          value !== initial &&
          initial >= min &&
          initial <= max &&
          (initial - min) % step === 0,
      )
      .sort((a, b) => Number(a.key.startsWith("auto")) - Number(b.key.startsWith("auto")))
      .map(({ key, initial }) => ({ key, value: initial }));
    const reset = controls.some(({ key }) => !position.includes(key))
      ? `<button type="button" class="quiet resetImage" ${resets.length ? "" : "disabled"}>Reset image settings</button>`
      : "";
    container.innerHTML =
      header +
      (groups
        ? `<fieldset class="column">${groups}${reset}</fieldset>`
        : "<small>Use the controls on this camera to change its settings.</small>");
    for (const field of container.querySelectorAll("[data-setting]")) {
      const key = field.dataset.setting;
      const row = rows.get(key);
      const input = field.querySelector("input,button");
      input.disabled = row.locked;
      const change = async (value) => {
        if (row.locked || row.value === value) return;
        const focused = document.activeElement === input;
        await send([{ key, value }]);
        if (focused && document.activeElement === document.body) $(input.id)?.focus({ preventScroll: true });
      };
      if (key.startsWith("auto")) input.onclick = () => change(row.value ? 0 : 1);
      else input.onchange = () => change(Number(input.value));
    }
    const button = container.querySelector(".resetImage");
    if (button) button.onclick = () => send(resets);
  }
  await send([{}]);
}
