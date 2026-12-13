const multipleInputs = { mic: "Microphone" };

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
  if (!capture[key] || !multipleInputs[key] || !unusedInputs(key).length) return "";
  return tool({ id: "addInput" + key, glyph: "plus", label: "Add " + multipleInputs[key].toLowerCase() });
}

function extraInputRows(key) {
  const ids = secondaryInputs(key);
  if (!ids.length) return "";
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
    <div class="devicePicker"><span>${icon(key)}</span>${picker({ id, label, values, value })}</div></div>`;
      })
      .join("") +
    (key === "mic" ? "<small>Each mic saves separately. The editor plays their mix.</small>" : "")
  );
}

function setExtraInputs({ key, ids }) {
  (prefs.extraDevices ||= {})[key] = ids;
  storePrefs();
  inputs();
}

function bindExtraInputs() {
  for (const [key, label] of Object.entries(multipleInputs)) {
    const ids = secondaryInputs(key);
    const add = "addInput" + key;
    if ($(add))
      click({
        id: add,
        run: () =>
          pickSource({
            items: unusedInputs(key),
            title: "Add " + label.toLowerCase(),
            symbol: key,
            current: "",
            choose: (item) => setExtraInputs({ key, ids: [...ids, item.id] }),
          }),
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
