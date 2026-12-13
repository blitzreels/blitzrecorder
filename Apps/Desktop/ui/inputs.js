const multipleInputs = { mic: "Microphone", camera: "Camera" };

function secondaryInputs(key) {
  if (!capture[key] || !multipleInputs[key]) return [];
  return [...new Set(prefs.extraDevices?.[key] || [])].filter(
    (id) => id !== capture[key] && init.devices[key].some((device) => device.id === id),
  );
}

function unusedInputs(key) {
  const used = [capture[key], ...secondaryInputs(key)];
  return init.devices[key].filter(({ id }) => !used.includes(id));
}

function secondaryTitle({ key, label }) {
  return secondaryInputs(key).length ? label + " 1" : label;
}

function extraInputButton(key) {
  if (key === "camera" || !capture[key] || !multipleInputs[key] || !unusedInputs(key).length) return "";
  return tool({ id: "addInput" + key, glyph: "plus", label: "Add " + multipleInputs[key].toLowerCase() });
}

function extraInputRows(key) {
  const ids = secondaryInputs(key);
  if (!capture[key] || !multipleInputs[key]) return "";
  const camera = key === "camera";
  if (!camera && !ids.length) return "";
  return (
    ids
      .map((value, index) => {
        const id = "extra" + key + index;
        const label = multipleInputs[key] + " " + (index + 2);
        const values = init.devices[key].filter(
          (device) => device.id !== capture[key] && (!ids.includes(device.id) || device.id === value),
        );
        return `<div class="field device"><div class="line"><label for="${id}">${label}<i class="indicator active"></i></label>
    ${tool({ id: "remove" + id, glyph: "close", label: "Remove " + label })}</div>
    <div class="devicePicker"><span>${icon(key)}</span>${picker({ id, label, values, value })}</div>${camera ? cameraDisclosure(index + 1) : ""}</div>`;
      })
      .join("") +
    (camera
      ? `<button class="quiet addCamera" id="addInputcamera">${icon("plus")}Add camera</button>`
      : "<small>Each mic saves separately. The editor plays their mix.</small>")
  );
}

function setExtraInputs({ key, ids }) {
  (prefs.extraDevices ||= {})[key] = ids;
  storePrefs();
  if (key === "camera") {
    normalizeAngles();
    captureChrome();
    preview();
  } else inputs();
}

function bindExtraInputs() {
  for (const [key, label] of Object.entries(multipleInputs)) {
    const ids = secondaryInputs(key);
    const add = "addInput" + key;
    if ($(add))
      click({
        id: add,
        run: () => {
          if (key === "camera" && !unusedInputs(key).length) {
            modal(`<div class="stack"><h2>Add camera</h2><p>Connect another camera, then refresh your devices.</p></div>
              <div class="actions"><button data-close>Cancel</button><button id="findPhone">${icon("phone")}iPhone Camera</button><button id="findCamera" class="primary">Refresh devices</button></div>`);
            click({
              id: "findPhone",
              run: () => {
                $("sheet").close();
                return openPhoneSettings(true);
              },
            });
            $("findCamera").onclick = () => {
              $("sheet").close();
              $("rescan").click();
            };
            return;
          }
          pickSource({
            items: unusedInputs(key),
            title: "Add " + label.toLowerCase(),
            symbol: key,
            current: "",
            choose: (item) => setExtraInputs({ key, ids: [...ids, item.id] }),
          });
        },
      });
    ids.forEach((value, index) => {
      const field = "extra" + key + index;
      $(field).onchange = (event) =>
        setExtraInputs({ key, ids: ids.map((entry) => (entry === value ? event.target.value : entry)) });
      click({
        id: "remove" + field,
        run: () => setExtraInputs({ key, ids: ids.filter((entry) => entry !== value) }),
      });
    });
  }
}

function cameraChoices() {
  if (page() === "capture") {
    return capture.camera
      ? [capture.camera, ...secondaryInputs("camera")].map((id, index) => ({
          id: index + 1,
          label:
            "Camera " +
            (index + 1) +
            " · " +
            (init.devices.camera.find((camera) => camera.id === id)?.label || id),
        }))
      : [];
  }
  return Object.keys(playback?.inputs || {})
    .filter((key) => /^camera(-[0-9]+)?$/.test(key))
    .map((key) => (key === "camera" ? 1 : Number(key.slice(7))))
    .sort((a, b) => a - b)
    .map((id) => {
      const source = metadata?.importedAngles?.find((row) => row.role === cameraRole(id));
      if (!source?.title) return { id, label: "Camera " + id };
      return { id, label: String(source.title) + (source.checkSync ? " · Check sync" : "") };
    });
}
function angleControls() {
  return edit.extras.segments.filter((section) => section.time <= position).at(-1)?.layout || edit.extras;
}
function angles() {
  const values = angleControls();
  const cameraAngle = values.cameraAngle ?? edit.extras.cameraAngle ?? 1;
  const second = values.secondCameraAngle ?? edit.extras.secondCameraAngle ?? 2;
  const secondCameraAngle =
    second !== cameraAngle && cameraChoices().some((option) => option.id === second)
      ? second
      : (cameraChoices().find((option) => option.id !== cameraAngle)?.id ?? 2);
  return { cameraAngle, secondCameraAngle };
}
function normalizeAngles() {
  const values = cameraChoices();
  if (!values.some((item) => item.id === edit.extras.cameraAngle)) edit.extras.cameraAngle = 1;
  edit.extras.secondCameraAngle = angles().secondCameraAngle;
  if (values.length < 2 && edit.scene.secondCameraEnabled) {
    Object.assign(edit.scene, {
      secondCameraEnabled: false,
      secondCameraFrame: null,
      cameraFrame: { x: 0, y: 0, width: 1, height: 1 },
    });
  }
}
function anglePicker() {
  const values = cameraChoices();
  if (values.length < 2 || activePause() || !currentScene().cameraEnabled) return "";
  const selection = angles();
  const duo = currentScene().secondCameraEnabled;
  return (duo ? ["cameraAngle", "secondCameraAngle"] : ["cameraAngle"])
    .map((id, index) => {
      const label = duo
        ? (layoutName() === layouts[0].id ? ["Top", "Bottom"] : ["Left", "Right"])[index]
        : "Camera";
      return `<div class="line angle"><label for="${id}">${label}</label>${picker({ id, values, label: label + " angle", value: selection[id] })}</div>`;
    })
    .join("");
}
function switchAngle({ selection, key, value }) {
  const partner = key === "cameraAngle" ? "secondCameraAngle" : "cameraAngle";
  return {
    ...selection,
    [partner]: selection[partner] === value ? selection[key] : selection[partner],
    [key]: value,
  };
}
function bindAngles() {
  for (const key of ["cameraAngle", "secondCameraAngle"]) {
    if (!$(key)) continue;
    $(key).onchange = (event) => {
      const selected = switchAngle({ selection: angles(), key, value: Number(event.target.value) });
      change(() => Object.assign(angleControls(), selected));
      if (page() === "capture") captureChrome();
      else editor();
    };
  }
}
