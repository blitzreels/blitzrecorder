"use strict";

async function smoke() {
  function check(condition) {
    if (!condition) throw Error("Integration check failed at " + new Error().stack);
  }
  async function until(predicate) {
    const deadline = performance.now() + 20000;
    while (!predicate()) {
      if (performance.now() > deadline)
        throw Error(
          "Timed out: " + predicate + " " + $("placeholder").textContent + " " + $("toast").textContent,
        );
      await new Promise((resolve) => setTimeout(resolve, 70));
    }
  }
  async function snapshot(name) {
    await document.fonts.ready;
    await new Promise((resolve) => setTimeout(resolve, 220));
    await native({ cmd: "snapshot", name });
  }
  await until(() => $("edit") && $("frame").complete && !$("frame").hidden);
  await snapshot("Recordings");
  check(page() === "library" && take.cameraPath && take.microphonePath && duration > 2.8);
  $("edit").click();
  await until(() => $("split") && !$("frame").hidden && $("frame").complete);
  await snapshot("Editor");
  const scene = await preset({ id: "pip" });
  scene.canvasWidth = 640;
  scene.canvasHeight = 360;
  scene.renderSettings = { ...defaults, exportFps: 24 };
  scene.screenCornerRadius = 6;
  scene.cameraCornerRadius = 6;
  change(() => {
    edit.scene = scene;
    edit.cuts = [];
    edit.extras.manualZoom = [
      {
        startTime: 1.5,
        peakStart: 1.8,
        peakEnd: 2.4,
        endTime: 2.8,
        centerX: 0.65,
        centerY: 0.6,
        targetScale: 1.65,
      },
    ];
  });
  await saved;
  await until(() => $("frame").complete && $("frame").naturalWidth === 640);
  const canvas = document.createElement("canvas");
  canvas.width = 160;
  canvas.height = 90;
  const ctx = canvas.getContext("2d");
  ctx.drawImage($("frame"), 0, 0, 160, 90);
  const row = ctx.getImageData(0, 26, 160, 1).data;
  if (row[44] < 170 || row[46] < 170 || row[512] > 100 || row[514] < 130)
    throw Error("Preview pixels differ");
  document.querySelector('[data-tab="motion"]').click();
  await snapshot("Motion");
  document.querySelector('[data-strength="strong"]').click();
  await saved;
  check(zoomEvents()[0].targetScale === 2.2);
  $("screenZoom").click();
  await saved;
  check(zoomEvents().length === 0);
  $("undo").click();
  await saved;
  $("undo").click();
  await saved;
  check(zoomEvents()[0].targetScale === 1.65);
  document.querySelector('[data-tab="layout"]').click();
  await seek(0.5);
  $("start").click();
  await seek(1.5);
  $("end").click();
  $("delete").click();
  await saved;
  check(edit.cuts.length === 1);
  $("undo").click();
  await saved;
  check(!edit.cuts.length);
  $("redo").click();
  await saved;
  await showLibrary();
  await openEditor(take);
  check(edit.cuts[0]?.end === 1.5 && config().exportFps === 24 && map.editedDuration > 1.9);
  $("export").click();
  await until(() => $("saveVideo"));
  await snapshot("Export");
  $("saveVideo").click();
  await until(() => $("revealExport") || $("retry"));
  if ($("retry")) throw Error($("sheet").textContent);
  $("sheet").close();
  Object.assign(prefs, { preview: false, devices: { screen: "", camera: "", mic: "", systemAudio: "" } });
  $("new").click();
  await until(() => page() === "capture" && $("record"));
  await snapshot("Capture");
  $("back").click();
  await until(() => page() === "editor" && $("split") && !busy);
  if (init.privateDisplay) {
    Object.assign(prefs, {
      delay: 0,
      preview: true,
      minimize: false,
      devices: { screen: "desktop", camera: "", mic: "", systemAudio: "" },
    });
    $("new").click();
    await until(() => page() === "capture" && $("record") && !$("frame").hidden && $("frame").complete);
    $("layers").click();
    document.querySelector('[data-format="Shorts 9:16"]').click();
    await until(() => $("frame").naturalHeight > $("frame").naturalWidth);
    check(!$("left").hidden && !$("inspector").hidden && $("stage").clientHeight > $("stage").clientWidth);
    $("record").click();
    await until(() => $("stop"));
    await until(() => recordedSeconds >= 1.3 && $("elapsed").textContent !== "00:00");
    $("stop").click();
    await until(() => page() === "editor" && $("split") && take.id !== "take-sample");
    await until(
      () => !$("frame").hidden && $("frame").complete && $("frame").naturalHeight > $("frame").naturalWidth,
    );
    check(edit.scene.canvasHeight === 1920 && duration > 1);
    document.querySelector('[data-tab="motion"]').click();
    check(playback.hasPointer && $("smoothed") && $("cursorScale"));
    document.querySelector('[data-ink="mint"]').click();
    await saved;
    check(edit.extras.cursor.ink === "mint");
    console.log("Recorded and reopened a vertical desktop take through the capture controls");
  }
  send({ nativeCommand: "studioReady", result: "ready" });
}
