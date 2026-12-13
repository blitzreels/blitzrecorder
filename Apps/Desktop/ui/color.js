"use strict";

const neutralGrade = { exposure: 0, contrast: 0, saturation: 0, warmth: 0, tint: 0, sourceLook: "standard" };
const cameraRole = (n) => (n === 1 ? "camera" : "camera-" + n);
let layoutPane = "layout",
  colorPane = "looks",
  gradeRole = "camera",
  compareOriginal = false,
  colorPreviewTimer;

function colorSettings() {
  const raw = edit.extras.cameraGrades;
  if (raw) return raw;
  const legacy = {};
  for (const field of ["Exposure", "Warmth", "Contrast", "Saturation"]) {
    const value = config()["cam" + field];
    if (value) legacy[field.toLowerCase()] = value;
  }
  return Object.keys(legacy).length ? { camera: legacy } : {};
}

function currentGrade() {
  return { ...neutralGrade, ...colorSettings()[gradeRole] };
}

function emptyGrade(grade) {
  return !grade.lut && Object.keys(neutralGrade).every((key) => grade[key] === neutralGrade[key]);
}

function commitColor(grade) {
  clearTimeout(colorPreviewTimer);
  compareOriginal = false;
  const grades = { ...colorSettings() };
  if (emptyGrade(grade)) delete grades[gradeRole];
  else grades[gradeRole] = grade;
  change(() => {
    edit.extras.cameraGrades = grades;
    for (const field of ["Exposure", "Contrast", "Saturation", "Warmth"]) config()["cam" + field] = 0;
  });
  inspector();
}

function previewColor(grade) {
  clearTimeout(colorPreviewTimer);
  const event = page() === "capture" ? "startPreview" : "setSceneStyle";
  if (event === "startPreview" && (!enabledPreview() || recording)) return;
  const preview = event === "startPreview" ? capturePayload() : payload();
  if (grade) preview.extras = { ...preview.extras, cameraGrades: { ...colorSettings(), [gradeRole]: grade } };
  return native({ cmd: event, ...preview }).catch(failure);
}

function restoreColor() {
  clearTimeout(colorPreviewTimer);
  if (!compareOriginal) return;
  compareOriginal = false;
  previewColor(null);
}

function colorSection() {
  const options = cameraChoices().map((item) => ({ id: cameraRole(item.id), label: "Camera " + item.id }));
  if (!options.some((item) => item.id === gradeRole)) gradeRole = options[0]?.id || "camera";
  if (!options.length) return "<p>This project has no camera to grade.</p>";
  const grade = currentGrade();
  const top = `${options.length > 1 ? picker({ id: "gradeCamera", label: "Camera", values: options, value: gradeRole }) : ""}
    <div class="line"><span>Compare</span>${segment({
      key: "compare",
      values: [
        { id: "before", label: "Before" },
        { id: "after", label: "After" },
      ],
      value: compareOriginal ? "before" : "after",
    })}</div>
    ${segment({
      key: "color-tool",
      values: [
        { id: "looks", label: "Looks" },
        { id: "adjust", label: "Adjust" },
        { id: "profile", label: "Profile" },
      ],
      value: colorPane,
    })}`;
  const reset = emptyGrade(grade)
    ? ""
    : `<button id="resetColor" class="quiet">Reset ${options.length > 1 ? "camera " + gradeRole.split("-").at(-1).replace("camera", "1") : "camera"}</button>`;
  if (colorPane === "adjust") {
    const knob = (label) =>
      slider({
        id: "grade" + label,
        label,
        min: label === "Exposure" ? -2 : -1,
        max: label === "Exposure" ? 2 : 1,
        step: 0.05,
        value: grade[label.toLowerCase()],
      });
    return sections(
      top,
      `<h3>Light</h3>${knob("Exposure")}${knob("Contrast")}`,
      `<h3>Color</h3>${knob("Saturation")}${knob("Warmth")}${knob("Tint")}`,
      reset,
    );
  }
  if (colorPane === "profile") {
    const selected = cameraColors.profiles.find((item) => item.id === grade.sourceLook);
    const custom = grade.lut && !grade.lut.lookID;
    return sections(
      top,
      `<h3>Camera profile</h3>
      ${picker({ id: "gradeProfile", label: "Camera profile", values: cameraColors.profiles, value: grade.sourceLook })}
      <small>${selected?.id === "standard" ? "Use for normal video or footage that already has color correction." : "Use for flat footage recorded in " + esc(selected?.label || "this profile") + "."}</small>`,
      `<h3>Custom LUT</h3>${custom ? `<div class="line"><span class="ellipsis">${esc(grade.lut.name)}</span><button class="quiet" id="removeLut">Remove</button></div>` : ""}
      <div class="row"><button id="loadLut">Import LUT…</button><button class="quiet" id="djiLuts">Get DJI LUTs</button></div>
      <input id="cubeFile" type="file" accept=".cube" hidden>
      <small>Import a 3D .cube file. The look travels with your project.</small>`,
      reset,
    );
  }
  const selected = cameraColors.looks.find((item) => item.id === grade.lut?.lookID);
  function card(item) {
    const active = item.id === "original" ? !grade.lut : item.id === grade.lut?.lookID;
    return `<button data-look-id="${item.id}" aria-pressed="${active}" title="${esc(item.tip)}">
      <img alt="" src="./looks/${item.id}.jpg" draggable="false"><span>${esc(item.label)}</span></button>`;
  }
  const original = { id: "original", label: "Original", tip: "Remove the look and keep your adjustments." };
  const groups = [...new Set(cameraColors.looks.map((item) => item.group))];
  const tiles = groups.map(
    (group, index) => `<h3>${group}</h3>
    <div class="lookTiles">${index === 0 ? card(original) : ""}${cameraColors.looks
      .filter((item) => item.group === group)
      .map(card)
      .join("")}</div>`,
  );
  return sections(
    top,
    `<div class="lookStrength">${slider({ id: "gradeStrength", label: "Strength", max: 100, value: Math.round((grade.lut?.strength ?? 1) * 100), unit: "%" })}</div>
    <small>${esc(selected?.tip || (grade.lut ? "Your LUT, " + grade.lut.name + ". Use Strength to blend it with the original." : "Your camera’s picture. Pick a look, then set how strong it is."))}</small>`,
    ...tiles,
    `<small>LUTs by Luttie (<button id="lookCredit" class="bare">luttie.app</button>)</small>`,
    reset,
  );
}

function bindColor() {
  if ($("gradeCamera"))
    $("gradeCamera").onchange = (event) => {
      restoreColor();
      gradeRole = event.target.value;
      inspector();
    };
  all("[data-compare]").forEach(
    (button) =>
      (button.onclick = () => {
        compareOriginal = button.dataset.compare === "before";
        previewColor(compareOriginal ? neutralGrade : null);
        inspector();
      }),
  );
  all("[data-color-tool]").forEach(
    (button) =>
      (button.onclick = () => {
        colorPane = button.dataset.colorTool;
        inspector();
      }),
  );
  all("[data-look-id]").forEach(
    (button) =>
      (button.onclick = () => {
        const grade = currentGrade();
        const item = cameraColors.looks.find((option) => option.id === button.dataset.lookId);
        if (item) grade.lut = { lookID: item.id, strength: item.strength };
        else delete grade.lut;
        commitColor(grade);
      }),
  );
  if ($("gradeStrength")) $("gradeStrength").disabled = !currentGrade().lut;
  for (const name of ["Exposure", "Contrast", "Saturation", "Warmth", "Tint", "Strength"]) {
    const knob = $("grade" + name);
    if (!knob) continue;
    function updated() {
      const grade = currentGrade(),
        value = Number(knob.value);
      if (name === "Strength") grade.lut = { ...grade.lut, strength: value / 100 };
      else grade[name.toLowerCase()] = value;
      return grade;
    }
    knob.oninput = () => {
      clearTimeout(colorPreviewTimer);
      if (compareOriginal || page() === "capture") return;
      colorPreviewTimer = setTimeout(() => {
        if (knob.isConnected) previewColor(updated());
      }, 90);
    };
    knob.onchange = () => commitColor(updated());
    knob.ondblclick = () => {
      knob.value =
        name === "Strength"
          ? (cameraColors.looks.find((item) => item.id === currentGrade().lut?.lookID)?.strength ?? 1) * 100
          : 0;
      commitColor(updated());
    };
  }
  if ($("gradeProfile"))
    $("gradeProfile").onchange = (event) =>
      commitColor({ ...currentGrade(), sourceLook: event.target.value });
  if ($("resetColor")) $("resetColor").onclick = () => commitColor({ ...neutralGrade });
  if ($("removeLut"))
    $("removeLut").onclick = () => {
      const grade = currentGrade();
      delete grade.lut;
      commitColor(grade);
    };
  if ($("lookCredit")) click({ id: "lookCredit", run: () => native({ cmd: "openLuttie" }) });
  if ($("djiLuts")) click({ id: "djiLuts", run: () => native({ cmd: "openDJILuts" }) });
  if ($("loadLut")) {
    $("loadLut").onclick = () => $("cubeFile").click();
    $("cubeFile").onchange = async (event) => {
      const file = event.target.files?.[0];
      if (!file) return;
      const token = opening,
        role = gradeRole,
        button = $("loadLut");
      button.disabled = true;
      button.textContent = "Importing…";
      try {
        if (file.size > 96 * 1024 * 1024 || !file.name.toLowerCase().endsWith(".cube"))
          throw Error("Choose a 3D .cube file up to 96 MB.");
        const { lut } = await engine({
          command: "importCameraLUT",
          text: await file.text(),
          name: file.name.slice(0, -5),
        });
        if (token !== opening || role !== gradeRole || !button.isConnected) return;
        colorPane = "looks";
        commitColor({ ...currentGrade(), lut });
      } catch (error) {
        failure(error);
      } finally {
        event.target.value = "";
        button.disabled = false;
        button.textContent = "Import LUT…";
      }
    };
  }
}
