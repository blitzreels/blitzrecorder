"use strict";

async function smoke(recovered) {
  function check(condition) {
    if (!condition) throw Error("Integration check failed at " + new Error().stack);
  }
  async function until(predicate) {
    const deadline = performance.now() + 20000;
    while (!predicate()) {
      if (performance.now() > deadline)
        throw Error(
          "Timed out: " +
            predicate +
            " " +
            $("placeholder").textContent +
            " " +
            $("toast").textContent +
            ` [${document.body.dataset.hud || page()} ${innerWidth}x${innerHeight} mode=${liveMode} resizing=${changingControls}]`,
        );
      await new Promise((resolve) => setTimeout(resolve, 70));
    }
  }
  if (init.recoveryTest) {
    check(recovered.length === 1 && library.length === 1 && !recovered[0].error);
    check(recovered[0].notes.length === 0);
    document.querySelector("[data-recovery]").click();
    await until(() => page() === "editor" && $("split") && !$("frame").hidden && $("frame").naturalWidth > 0);
    check(duration > 3 && take.microphonePath && take.screenPath);
    check(take.directory.includes("-recovered-"));
    check((await native({ cmd: "recoverRecordings" })).items.length === 0);
    document.querySelector('[data-tab="privacy"]').click();
    $("scanVideo").click();
    $("cancelScan").click();
    check(!scanSession);
    await $("scanVideo").onclick(new Event("click"));
    if (scanSession?.error) throw Error(scanSession.error);
    const results = reviewFindings();
    if (!results.some((item) => item.kind === "email") || !results.some((item) => item.kind === "card")) {
      throw Error("Incomplete local privacy detection: " + results.map((item) => item.kind).join(", "));
    }
    check(!JSON.stringify(results).includes("@") && !JSON.stringify(results).includes("4242"));
    $("hideAll").click();
    await saved;
    check(edit.extras.masks.length === results.length && reviewFindings().length === 0);
    undo();
    await saved;
    check(!edit.extras.masks.length && reviewFindings().length === results.length);
    undo(true);
    await saved;
    await openEditor(take);
    check(
      edit.extras.masks.length === results.length &&
        edit.extras.masks.every((item) => item.source === "screen"),
    );
    const canvas = document.createElement("canvas");
    canvas.width = 320;
    canvas.height = 180;
    const context = canvas.getContext("2d");
    await until(() => {
      if ($("frame").hidden || !$("frame").complete || !$("frame").naturalWidth) return false;
      context.drawImage($("frame"), 0, 0, 320, 180);
      return results.every((area) => {
        const values = context.getImageData(
          Math.round(320 * (area.x + area.width / 2)),
          Math.round(180 * (area.y + area.height / 2)),
          1,
          1,
        );
        return Math.max(...values.data.slice(0, 3)) < 45;
      });
    });
    send({ nativeCommand: "studioReady", result: "ready" });
    return;
  }
  check(!recovered.length);
  async function playAcrossCut() {
    const receive = window.receiveStudioMessage;
    let last = position;
    let finished = false;
    let timer;
    const crossing = new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(Error("Playback stalled at " + last)), 18000);
      window.receiveStudioMessage = (data) => {
        receive(data);
        if (data.event === "frame" && data.mode === "playback") {
          last = data.timeSec;
          if (last >= 1.5) resolve();
        } else if (data.event === "playbackState" && data.ended) {
          finished = true;
          if (last < 1.5) reject(Error("Playback ended before crossing the cut at " + last));
        }
      };
    });
    try {
      await togglePlay();
      await crossing;
      if (!finished && playing) await togglePlay();
    } finally {
      clearTimeout(timer);
      window.receiveStudioMessage = receive;
    }
  }
  const screenshotErrors = [];
  async function snapshot(name) {
    await document.fonts.ready;
    check((await document.fonts.load('550 13px "Inter"', "BlitzRecorder")).length > 0);
    await new Promise((resolve) => setTimeout(resolve, 220));
    const view =
      name === "Selection"
        ? $("detail")
        : document.body.dataset.hud
          ? $("dock")
          : page() === "settings"
            ? $("preferences")
            : page() === "shared"
              ? $("sharedLibrary")
              : $("viewport");
    const repaint = windowsHost
      ? setInterval(() => {
          view.style.opacity = view.style.opacity === "0.999" ? "1" : "0.999";
        }, 140)
      : null;
    await Promise.race([
      native({ cmd: "snapshot", name }),
      new Promise((_, reject) => setTimeout(() => reject(Error("Screenshot timed out for " + name)), 12000)),
    ]).catch((error) => screenshotErrors.push(name + ": " + error.message));
    if (repaint) {
      clearInterval(repaint);
      view.style.opacity = "";
    }
  }
  if (init.phoneTestPort) {
    await phoneSmoke({ check, until, snapshot });
    if (screenshotErrors.length) throw Error(screenshotErrors.join(", "));
    send({ nativeCommand: "studioReady", result: "ready" });
    return;
  }
  await until(() => $("edit") && $("frame").complete && !$("frame").hidden);
  const sampleDirectory = take.directory;
  if (windowsHost) check(pathKey("/C:/Video files/new") === pathKey("C:\\Video files\\new"));
  await settings();
  check(page() === "settings" && $("includeCursor") && $("paneContent"));
  await snapshot("Settings");
  if (init.floatingControls) {
    $("includesRecorderUI").click();
    check(prefs.includesRecorderUI);
    $("includesRecorderUI").click();
  }
  $("quality").click();
  check(recordingQuality().format === "mov" && recordingQuality().audioQuality === "standard");
  document.querySelector('#paneContent [data-container="m4v"]').click();
  document.querySelector('#paneContent [data-sound="studio"]').click();
  check(recordingQuality().format === "m4v" && recordingQuality().audioQuality === "studio");
  document.querySelector('#paneContent [data-container="mov"]').click();
  document.querySelector('#paneContent [data-sound="standard"]').click();
  document.querySelector('[data-resolution="2160"]').click();
  document.querySelector('[data-fps="60"]').click();
  check(recordingQuality().label === "4K" && recordingQuality().cameraFloor === 18000000);
  document.querySelector('[data-bitrate="custom"]').click();
  $("videoMbps").value = "21";
  $("videoMbps").dispatchEvent(new Event("change"));
  check(recordingQuality().videoBitrate === 21000000);
  document.querySelector('[data-bitrate="automatic"]').click();
  document.querySelector('[data-fps="30"]').click();
  document.querySelector('[data-resolution="1080"]').click();
  document.querySelector('[data-pane="Recording"]').click();
  $("includeCursor").click();
  check(!prefs.includeCursor);
  $("includeCursor").click();
  document.querySelector('[data-pane="Transcription"]').click();
  check(hasAutomaticSpeech());
  await until(() => $("manageNotesModel") && all("[data-speech-model]").length === 4);
  check($("manageNotesModel").textContent.includes("1.12 GB") && !prefs.readsScreen);
  $("liveNotes").click();
  check(!prefs.liveNotes);
  $("liveNotes").click();
  check(prefs.liveNotes);
  document.querySelector('[data-speech-model="whisperMedium"]').click();
  check($("installModel") && $("installModel").textContent.includes("539 MB"));
  document.querySelector('[data-speech-model="base"]').click();
  check(prefs.speechModel === "base" && !$("installModel"));
  $("automaticSpeech").click();
  check(!hasAutomaticSpeech());
  $("automaticSpeech").click();
  $("speechVocabulary").value = "Country, America, country";
  $("speechVocabulary").dispatchEvent(new Event("input"));
  check(prefs.speechVocabulary.includes("America"));
  $("speechLanguage").value = "en";
  $("speechLanguage").dispatchEvent(new Event("change"));
  $("speechSource").value = "systemAudio";
  $("speechSource").dispatchEvent(new Event("change"));
  check(prefs.speechSource === "systemAudio" && prefs.speechLanguage === "en");
  $("speechSource").value = "auto";
  $("speechSource").dispatchEvent(new Event("change"));
  document.querySelector('[data-pref-speaker-count="two"]').click();
  check(prefs.speakerCount === "two");
  document.querySelector('[data-pref-speaker-count="automatic"]').click();
  check(prefs.speakerCount === "automatic");
  await until(() => all("[data-speech-model]").length === 4);
  await snapshot("Transcription");
  document.querySelector('[data-pane="Appearance"]').click();
  $("silver").click();
  check(prefs.accent === "Graphite" && document.documentElement.dataset.finish === "Satin");
  document.querySelector('[data-prefaccent="Mint"]').click();
  document.querySelector('[data-preffinish="Glow"]').click();
  await showShared();
  check(page() === "shared" && $("signIn") && $("workspace").hidden);
  await snapshot("Shared");
  check($("hostingEmail").type === "email" && $("signIn").disabled);
  $("hostingEmail").value = "example@example.invalid";
  $("hostingEmail").dispatchEvent(new Event("input"));
  check(!$("signIn").disabled);
  connectToHosting({ next: showShared, email: "example@example.invalid" });
  check($("sheet").open && $("credential").autocomplete === "one-time-code");
  $("sheet").close();
  await browseFolder("");
  await until(() => $("edit") && $("frame").complete && !$("frame").hidden);
  $("newFolder").click();
  $("folderName").value = "Product demos";
  $("createFolder").requestSubmit();
  await until(() => $("first") && activeFolder === "Product demos");
  $("recordings").click();
  await until(() => $("organize") && !activeFolder);
  $("organize").click();
  $("name").value = "Recording walkthrough";
  $("destinationFolder").value = "Product demos";
  $("renameNow").click();
  await until(
    () =>
      activeFolder === "Product demos" &&
      take?.title === "Product demos - Recording walkthrough" &&
      $("edit") &&
      !$("frame").hidden &&
      $("frame").complete,
  );
  check(
    take.directory === sampleDirectory &&
      filtered().length === 1 &&
      folderItem(take).title === "Recording walkthrough",
  );
  await browseFolder("");
  await until(() => !activeFolder && $("edit") && !$("frame").hidden && $("frame").complete);
  $("search").value = "walkthrough";
  $("search").dispatchEvent(new Event("input"));
  check(filtered().length === 1 && filtered()[0].directory === sampleDirectory);
  $("search").value = "";
  $("search").dispatchEvent(new Event("input"));
  await snapshot("Recordings");
  document.querySelector('[data-detail="Files"]').click();
  check(
    metadata.sourceFiles.some((file) => file.label === "Camera") &&
      metadata.sourceFiles.some((file) => file.label === "Microphone"),
  );
  check(all(".sources .asset").length === metadata.sourceFiles.length);
  await snapshot("Files");
  document.querySelector('[data-detail="Transcript"]').click();
  check(page() === "library" && take.cameraPath && take.microphonePath && duration > 2.8);
  $("edit").click();
  await until(() => $("split") && !$("frame").hidden && $("frame").complete);
  check(
    !$("togglescreen") && !$("togglecamera") && $("toggleTracks").getAttribute("aria-expanded") === "false",
  );
  $("toggleTracks").click();
  check($("togglescreen") && $("togglecamera"));
  $("toggleTracks").click();
  await until(() => playback.peaks.length > 10 && $("lanes").dataset.screenStrip === "ready");
  await snapshot("Editor");
  document.querySelector('[data-tab="cleanup"]').click();
  await until(() => $("autoLevel") && cleanup.status === "ready");
  check(!edit.cuts.length && cleanup.settings.automaticThreshold);
  document.querySelector('[data-strength="balanced"]').click();
  await until(() => $("autoLevel") && cleanup.settings.intensity === 2);
  $("fineTune").open = true;
  $("autoLevel").click();
  await until(() => $("threshold"));
  $("threshold").value = "-5";
  $("threshold").dispatchEvent(new Event("change"));
  await until(() => $("applySilence") && !$("applySilence").disabled);
  await snapshot("Cleanup");
  const suggestion = selectedCuts()[0];
  check(keepPauseAt((suggestion.start + suggestion.end) / 2) && $("applySilence").disabled);
  document.querySelector("[data-keep]").click();
  const receivePreview = window.receiveStudioMessage;
  let auditionEnded = false;
  window.receiveStudioMessage = (data) => {
    if (data.event === "playbackState" && data.ended && audition) auditionEnded = true;
    receivePreview(data);
  };
  try {
    $("listenCuts").click();
    await until(() => auditionEnded && !playing && !audition);
  } finally {
    window.receiveStudioMessage = receivePreview;
  }
  const beforeAudition = await engine({ command: "openTake", ...project() });
  check(!edit.cuts.length && !beforeAudition.take.cuts.length);
  $("applySilence").click();
  await until(() => $("restoreSilence"));
  await saved;
  check(edit.cuts.length === 1 && edit.cuts[0].kind === "silence" && map.editedDuration < 0.7);
  $("restoreSilence").click();
  await saved;
  check(!edit.cuts.length && map.editedDuration > 2.8);
  document.querySelector('[data-cleanup="mistakes"]').click();
  check($("transcribe"));
  $("undo").click();
  await saved;
  check(edit.cuts.length === 1);
  $("redo").click();
  await saved;
  check(!edit.cuts.length);
  document.querySelector('[data-tab="layout"]').click();
  if (take.systemAudioPath) {
    document.querySelector('[data-tab="text"]').click();
    document.querySelector('[data-text-pane="captions"]').click();
    await transcribe();
    check(transcript.words?.length && /country/i.test(transcript.text) && edit.captions.cues.length);
    check(
      transcript.words.every((word) => word.source === "systemAudio") && transcript.words[0].startTime > 0.45,
    );
    check(transcript.speakers.length === 1 && transcript.speakers[0].context === "System audio");
    check(transcript.speakers[0].voice?.model === "wespeaker-resnet34-lm-v1");
    document.querySelector("[data-speaker]").click();
    $("speakerName").value = "Guest";
    $("speakerEdit").requestSubmit();
    await until(() => !$("sheet").open);
    await openEditor(take);
    check(transcript.speakers[0].name === "Guest");
    check(/country/i.test(transcript.text) && edit.captions.cues.length > 0);
    document.querySelector('[data-tab="text"]').click();
    document.querySelector('[data-text-pane="captions"]').click();
    await until(() => $("speechStrip")?.width > 300);
    await until(() => !$("frame").hidden && $("frame").naturalWidth > 0);
    const spoken = speechStrip.layout.runs.filter((run) => run.item.kind === "word");
    check(spoken.length >= 4);
    const selectWord = ({ run, ctrlKey = false, shiftKey = false }) => {
      const strip = $("speechStrip").getBoundingClientRect();
      const bounds = $("markers").getBoundingClientRect();
      for (const type of ["pointerdown", "pointerup"])
        $("markers").dispatchEvent(
          new PointerEvent(type, {
            bubbles: true,
            pointerId: 51,
            ctrlKey,
            shiftKey,
            clientX: bounds.left + (bounds.width * (run.left + run.right) * 0.5) / railTime.length,
            clientY: strip.top + strip.height * 0.5,
          }),
        );
    };
    selectWord({ run: spoken[0] });
    selectWord({ run: spoken[2], shiftKey: true });
    check(pickedRanges?.ranges.length === 3 && !edit.cuts.length);
    const middle = document.querySelector(`[data-word="${spoken[1].item.index}"]`);
    middle.dispatchEvent(new MouseEvent("click", { ctrlKey: true, bubbles: true }));
    check(pickedRanges?.ranges.length === 2 && $("rangeSet")?.childElementCount === 2);
    const speakerLabel = document.querySelector("[data-speaker] strong");
    check(speakerLabel?.textContent === "Guest" && speakerLabel.scrollWidth <= speakerLabel.clientWidth + 2);
    await snapshot("Transcript");
    $("delete").click();
    await saved;
    check(edit.cuts.length === 2 && Math.abs(edit.cuts[1].start - spoken[2].left) < 0.02);
    undo();
    await saved;
    check(!edit.cuts.length);
    document.querySelector('[data-tab="audio"]').click();
    document.querySelector('[data-mute="systemAudio"]').click();
    await saved;
    check(edit.extras.systemAudioVolume === 0);
    document.querySelector('[data-tab="layout"]').click();
  } else if (init.privateDisplay) {
    throw Error("No system track available for the transcription check");
  }
  $("ai").click();
  await until(() => $("sheet").open && $("projectPrompt"));
  check($("projectPrompt").value.includes("project_frame"));
  $("setupAgents").click();
  const entry = JSON.parse($("agentConfig").value).mcpServers.blitzrecorder;
  check(entry.command && entry.args[2] === init.outputRoot && entry.args.length === 3);
  document.querySelector('[data-agent-access="edit"]').click();
  check(
    !$("agentEditInfo").hidden &&
      JSON.parse($("agentConfig").value).mcpServers.blitzrecorder.args.at(-1) === "--allow-edits",
  );
  document.querySelector('[data-agent-access="export"]').click();
  check(
    !$("agentExportInfo").hidden &&
      JSON.parse($("agentConfig").value).mcpServers.blitzrecorder.args.slice(-2).join(" ") ===
        "--allow-edits --allow-exports",
  );
  document.querySelector('[data-agent-access="read"]').click();
  check(
    $("agentEditInfo").hidden &&
      JSON.parse($("agentConfig").value).mcpServers.blitzrecorder.args.length === 3,
  );
  $("sheet").close();
  $("share").click();
  await until(() => $("sheet").open && $("credential"));
  $("sheet").close();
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
  $("moreBackgrounds").open = true;
  document.querySelector('[data-bg="electric"]').click();
  await saved;
  check(currentBackground().id === "electric");
  await until(() => $("frame").complete && $("frame").naturalWidth === 640);
  const canvas = document.createElement("canvas");
  canvas.width = 160;
  canvas.height = 90;
  const ctx = canvas.getContext("2d");
  await until(() => {
    if (!$("frame").complete || !$("frame").naturalWidth) return false;
    ctx.drawImage($("frame"), 0, 0, 160, 90);
    const [red, green, blue] = ctx.getImageData(0, 0, 1, 1).data;
    return blue > 140 && blue > red + 90 && green > 50;
  });
  await until(() => !$("placement").hidden);
  const cameraControl = document.querySelector('[data-place="camera"]');
  check(!cameraControl.hidden && cameraControl.querySelectorAll("[data-grip]").length === 8);
  const before = currentScene().cameraFrame.x;
  const originalPosition = position;
  cameraControl.focus();
  await snapshot("Layout");
  cameraControl.dispatchEvent(new KeyboardEvent("keydown", { key: "ArrowLeft", bubbles: true }));
  await saved;
  check(currentScene().cameraFrame.x < before && position === originalPosition);
  const currentMeta = (await engine({ command: "openTake", directory: take.directory })).take;
  check(currentMeta.scene.cameraFrame.x < before);
  $("undo").click();
  await saved;
  check(currentScene().cameraFrame.x === before);
  const box = movedFrame({
    frame: { x: 0.2, y: 0.3, width: 0.4, height: 0.3 },
    key: "screen",
    dx: -0.197,
    dy: 0.05,
    pixels: { width: 500, height: 300 },
    handle: "nw",
    other: null,
    snap: true,
  });
  check(
    box.box.x === 0 && Math.abs(box.box.width - 0.6) < 0.0001 && Math.abs(box.box.height - 0.25) < 0.0001,
  );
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
  check(all("[data-zoompoint]").length === 4);
  document.querySelector('[data-zoompoint="1"]').click();
  await until(() => $("pointTime") && Math.abs(position - 1.8) < 0.06);
  document.querySelector('[data-curve="linear"]').click();
  await saved;
  check(edit.extras.zoomKeyframes[1].easing === "linear");
  $("pointx").value = "65";
  $("pointx").dispatchEvent(new Event("change"));
  await saved;
  check(edit.extras.zoomKeyframes[1].position.x === 0.65);
  $("pointTime").value = "1.75";
  $("pointTime").dispatchEvent(new Event("change"));
  await saved;
  await until(() => Math.abs(position - 1.75) < 0.05);
  await seek(2.15);
  $("addPoint").click();
  await saved;
  await until(() => edit.extras.zoomKeyframes.length === 5 && selectedZoomPoint === 2);
  $("removePoint").click();
  await saved;
  check(edit.extras.zoomKeyframes.length === 4 && edit.extras.zoomKeyframes[1].time === 1.75);
  const reopenedMotion = await native({ cmd: "metadata", ...project() });
  check(
    reopenedMotion.extras.zoomKeyframes[1].easing === "linear" &&
      reopenedMotion.extras.zoomKeyframes[1].position.x === 0.65,
  );
  document.querySelector('[data-tab="layout"]').click();
  $("shortcuts").click();
  check($("sheet").open && $("sheet").textContent.includes("Split at playhead"));
  $("sheet").close();
  await seek(0.5);
  $("rangeMenu").open = true;
  $("start").click();
  check(!$("rangeMenu").open && markIn === 0.5);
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
  if (
    currentBackground().id !== "electric" ||
    edit.cuts[0]?.start !== 0.5 ||
    edit.cuts[0]?.end !== 1.5 ||
    config().exportFps !== 24 ||
    Math.abs(map.editedDuration - 2) > 0.06
  )
    throw Error("Reopen mismatch " + JSON.stringify({ cuts: edit.cuts, config: config(), map }));
  const keypress = ({ key, ...options }) =>
    document.dispatchEvent(new KeyboardEvent("keydown", { key, ...options, bubbles: true }));
  check(!railTime.showRemoved && videoClips.length === 2);
  check(Math.abs(railTime.output(1.6) - 0.6) < 0.001 && railTime.source({ time: 0.5 }) === 1.5);
  check(all(".composite [data-edge]").length === 4);
  $("removedTime").click();
  check(railTime.showRemoved && Math.abs(railTime.length - duration) < 0.01);
  setSelection({ start: 0.8, end: 1.2 });
  keypress({ key: "Delete", shiftKey: true });
  await saved;
  check(edit.cuts.length === 2 && edit.cuts[0].end === 0.8 && edit.cuts[1].start === 1.2);
  undo();
  await saved;
  check(edit.cuts.length === 1 && railTime.showRemoved);
  $("removedTime").click();
  trimClip(trimEdge({ clips: videoClips, index: 1, left: true, delta: -0.25, duration }));
  await saved;
  check(edit.cuts[0].end === 1.25);
  undo();
  await saved;
  check(edit.cuts[0].end === 1.5);
  await seek(1.75);
  keypress({ key: "b", ctrlKey: true });
  await saved;
  check(videoClips.length === 3 && edit.extras.segments.length === 1);
  keypress({ key: "ArrowDown" });
  await until(() => position > duration - 0.05);
  keypress({ key: "ArrowUp" });
  await until(() => Math.abs(position - 1.75) < 0.05);
  keypress({ key: "=", ctrlKey: true });
  check(zoom > 1);
  keypress({ key: "f" });
  check(zoom === 1);
  undo();
  await saved;
  check(!edit.extras.segments.length);
  $("toggleTracks").click();
  document.querySelector('[data-track-label="microphone"]').click();
  keypress({ key: "m" });
  await saved;
  check(edit.extras.microphoneVolume === 0);
  keypress({ key: "h" });
  await saved;
  check(edit.extras.microphoneVolume === 1);
  document.querySelector('[data-track-label="screen"]').click();
  keypress({ key: "Delete" });
  await saved;
  const hidden = await native({ cmd: "metadata", ...project() });
  check(hidden.extras.hiddenVideoSources.includes("Screen") && edit.scene.screenEnabled);
  keypress({ key: "h" });
  await saved;
  check(!isHidden("screen"));
  keypress({ key: "Escape" });
  await seek(1.75);
  keypress({ key: "2" });
  await cuttingAngles;
  check(edit.extras.segments[0].layout.cameraAngle === 2 && !currentScene().screenEnabled);
  await until(() => $("lanes").style.getPropertyValue("--film-camera-2") && $("toast").hidden);
  await snapshot("Timeline");
  keypress({ key: "3" });
  await cuttingAngles;
  check(edit.extras.segments.length === 1 && currentScene().secondCameraEnabled);
  undo();
  undo();
  await saved;
  check(!edit.extras.segments.length);
  $("toggleTracks").click();
  keypress({ key: "j" });
  await until(() => position < 0.05);
  document.querySelector('[data-tab="audio"]').click();
  setSelection({ start: 1.6, end: 2.1 });
  $("muteRangemicrophone").click();
  await saved;
  check(edit.extras.audioRegions.length === 1 && edit.extras.audioRegions[0].volume === 0);
  await until(() => !$("frame").hidden && $("frame").complete && $("frame").naturalWidth === 640);
  $("audioRegions").scrollIntoView({ block: "start" });
  await snapshot("Audio");
  setSelection({ start: 1.7, end: 1.9 });
  $("rangeGainmicrophone").value = "40";
  $("rangeGainmicrophone").dispatchEvent(new Event("change"));
  await saved;
  check(edit.extras.audioRegions.length === 3 && edit.extras.audioRegions[1].volume === 0.4);
  $("undo").click();
  await saved;
  check(edit.extras.audioRegions.length === 1);
  setSelection({ start: null, end: null });
  await openEditor(take);
  check(edit.extras.audioRegions[0].start === 1.6 && edit.extras.audioRegions[0].end === 2.1);
  await monitorUpdate({ speed: 1.5, monitor: 0 });
  await seek(0.3);
  await playAcrossCut();
  check(!playing && monitorOptions().monitor === 0 && monitorOptions().speed === 1.5);
  await seek(0);
  $("export").click();
  await until(() => $("saveVideo"));
  let initialButton = $("saveVideo");
  document.querySelector('#sheet [data-resolution="1080"]').click();
  await until(() => $("saveVideo") !== initialButton && config().exportHeight === 1080);
  $("exportAdvanced").open = true;
  initialButton = $("saveVideo");
  document.querySelector('#sheet [data-quality="web"]').click();
  await until(() => $("saveVideo") !== initialButton && exportPreferences().quality === "web");
  $("exportAdvanced").open = false;
  await saved;
  check(config().exportFps <= 30);
  await customizeExport({ quality: "web", height: 0, fps: 24 });
  await saved;
  await snapshot("Export");
  $("saveVideo").click();
  await until(() => $("revealExport") || $("retry"));
  if ($("retry")) throw Error($("sheet").textContent);
  $("sheet").close();
  const camera = await preset({ id: "camera" });
  document.querySelector('[data-tab="audio"]').click();
  document.querySelector('[data-mute="microphone"]').click();
  await saved;
  check(edit.extras.microphoneVolume === 0);
  document.querySelector('[data-tab="privacy"]').click();
  await seek(0.1);
  await until(() => !privacyCanvas.hidden && maskLayers.some((layer) => layer.source === "screen"));
  document.querySelector('[data-mask-style="cover"]').click();
  await until(() => drawStyle === "cover");
  const areaScreen = maskLayers.find((layer) => layer.source === "screen");
  const canvasBounds = privacyCanvas.getBoundingClientRect();
  const drawArea = ({ type, x, y, node = privacyCanvas }) =>
    node.dispatchEvent(
      new PointerEvent(type, {
        bubbles: true,
        pointerId: 22,
        clientX: canvasBounds.left + canvasBounds.width * (areaScreen.frame.x + x * areaScreen.frame.width),
        clientY: canvasBounds.top + canvasBounds.height * (areaScreen.frame.y + y * areaScreen.frame.height),
      }),
    );
  drawArea({ type: "pointerdown", x: 0.25, y: 0.4 });
  drawArea({ type: "pointermove", x: 0.73, y: 0.61 });
  drawArea({ type: "pointerup", x: 0.75, y: 0.6 });
  await saved;
  check(edit.extras.masks[0].source === "screen");
  await until(() => !privacyCanvas.hidden && privacyCanvas.querySelector(".chosen [data-grip=se]"));
  const oldWidth = edit.extras.masks[0].width;
  drawArea({
    type: "pointerdown",
    x: 0.75,
    y: 0.6,
    node: privacyCanvas.querySelector(".chosen [data-grip=se]"),
  });
  drawArea({ type: "pointerup", x: 0.85, y: 0.64 });
  check(edit.extras.masks[0].width > oldWidth + 0.03);
  undo();
  await saved;
  check(edit.extras.masks[0].width === oldWidth);
  $("wholeMask").click();
  await saved;
  await until(() => {
    if (
      privacyCanvas.hidden ||
      !privacyCanvas.querySelector(".chosen") ||
      !$("frame").complete ||
      !$("frame").naturalWidth
    )
      return false;
    ctx.drawImage($("frame"), 0, 0, 160, 90);
    return Math.max(...ctx.getImageData(80, 45, 1, 1).data.slice(0, 3)) < 25;
  });
  await snapshot("Privacy");
  $("maskSource0").value = "canvas";
  $("maskSource0").dispatchEvent(new Event("change"));
  await saved;
  check(edit.extras.masks[0].source === "canvas");
  change(() => {
    edit.extras.segments = [{ time: 1.75, layout: extractLayout(camera) }];
  });
  await saved;
  document.querySelector('[data-tab="text"]').click();
  document.querySelector('[data-text-pane="captions"]').click();
  check(
    parseSubtitles({ text: "WEBVTT\n\n00:01.200 --> 00:02.200\nA subtitle", limit: duration })[0].start ===
      1.2,
  );
  if (edit.captions.cues.length) {
    $("captionFromSpeech").click();
    check($("sheet").open && $("replaceCues"));
    $("sheet").close();
    document.querySelector("[data-cue]").click();
    await until(() => $("captionText"));
    $("deleteCaption").click();
    await saved;
  }
  check(!edit.captions.cues.length);
  markIn = 1.8;
  markOut = 2.8;
  $("addCaption").click();
  await until(() => $("captionText"));
  await saved;
  $("captionText").value = "BlitzRecorder";
  $("captionText").dispatchEvent(new Event("change"));
  await saved;
  $("captionend").value = "2.75";
  $("captionend").dispatchEvent(new Event("change"));
  await saved;
  $("shadow").click();
  await saved;
  $("subtitleTop").value = "58";
  $("subtitleTop").dispatchEvent(new Event("change"));
  await saved;
  clearRange();
  check(edit.captions.cues[0].end === 2.75 && edit.captions.frame[0][1] === 0.58 && !edit.captions.shadow);
  for (const format of ["srt", "vtt"]) {
    await $(format).onclick(new Event("click"));
    check($("toast").textContent.includes("." + format));
  }
  await seek(2.2);
  await until(() => !$("caption").hidden);
  check($("caption").width === Math.floor(640 * 0.86));
  await openEditor(take);
  check(
    edit.extras.masks.length === 1 &&
      edit.extras.segments.length === 1 &&
      edit.captions.cues.length === 1 &&
      edit.captions.frame[0][1] === 0.58 &&
      edit.captions.cues[0].text === "BlitzRecorder",
  );
  check(
    metadata.exports.length === 1 &&
      metadata.exports[0].quality === "web" &&
      metadata.exports[0].width === 640 &&
      metadata.exports[0].framesPerSecond === 24 &&
      exportPreferences().quality === "web",
  );
  await seek(2);
  const captionBounds = copy(edit.captions.frame);
  await dragType({ kind: "caption", handle: "", dx: 0, dy: -0.1 });
  check(Math.abs(edit.captions.frame[0][1] - captionBounds[0][1] + 0.1) < 0.01);
  undo();
  await saved;
  check(JSON.stringify(edit.captions.frame) === JSON.stringify(captionBounds));
  clearRange();
  showRange();
  await seek(2.2);
  await until(() => {
    if (!$("frame").complete || !$("frame").naturalWidth) return false;
    ctx.drawImage($("frame"), 0, 0, 160, 90);
    return [...ctx.getImageData(80, 45, 1, 1).data.slice(0, 3)].every((v) => v < 25);
  });
  const result = await exportVideo();
  if (!result?.outputPath) throw Error($("sheet").textContent);
  $("sheet").close();
  document.querySelector('[data-tab="audio"]').click();
  $("addMusic").click();
  await until(() => !busy && $("musicVolume"));
  await saved;
  check(edit.extras.music.title === "audio" && edit.extras.music.volume === 0.18);
  $("musicVolume").value = "60";
  $("musicVolume").dispatchEvent(new Event("change"));
  await saved;
  $("muteMusic").click();
  await saved;
  check(edit.extras.music.muted);
  $("undo").click();
  await saved;
  check(!edit.extras.music.muted);
  $("removeMusic").click();
  await saved;
  check(!edit.extras.music);
  $("undo").click();
  await saved;
  await openEditor(take);
  check(!edit.extras.music.missing && edit.extras.music.volume === 0.6 && !edit.extras.music.muted);
  await seek(0);
  await monitorUpdate({ speed: 1, monitor: 0.2 });
  await playAcrossCut();
  await seek(0.25);
  change(() => {
    edit.extras.masks = [];
    edit.captions.isEnabled = false;
    edit.extras.segments = [
      { time: 1.75, layout: { ...extractLayout(camera), pauseMessage: pauseTitle } },
      { time: 2.45, layout: { ...extractLayout(camera), pauseMessage: "" } },
    ];
  });
  document.querySelector('[data-tab="text"]').click();
  check($("addTitle").disabled && !$("addCaption"));
  $("newTitle").value = "A draft";
  $("newTitle").dispatchEvent(new Event("input"));
  document.querySelector('[data-title-preset="lowerThird"]').click();
  check(!$("addTitle").disabled && !edit.extras.textOverlays.length);
  $("addTitle").click();
  await until(() => $("titleText"));
  check($("titleText").value === "A draft" && edit.extras.textOverlays[0].frame.x === 0.06);
  document.querySelector('[data-title-preset="title"]').click();
  check(edit.extras.textOverlays[0].frame.y === 0.12 && edit.extras.textOverlays[0].fadeSeconds === 0.25);
  $("finishTitle").click();
  check($("newTitle") && !$("newTitle").value && !$("titleText"));
  document.querySelector("[data-select-title]").click();
  await until(() => $("titleText"));
  for (const [id, value] of Object.entries({
    titleText: "Test title",
    titlestart: "0.1",
    titleend: "1.65",
    textcolor: "#ff18ed",
    textfade: "0.05",
  })) {
    $(id).value = value;
    $(id).dispatchEvent(new Event("change"));
  }
  await saved;
  await openEditor(take);
  check(edit.extras.textOverlays.length === 1 && edit.extras.textOverlays[0].text === "Test title");
  async function dragType({ kind, handle, dx, dy }) {
    const findNode = () => textCanvas.querySelector(`[data-kind="${kind}"]`);
    await until(() => !textCanvas.hidden && findNode());
    const node = findNode();
    const button = handle ? node.querySelector(`[data-grip="${handle}"]`) : node;
    const rect = button.getBoundingClientRect();
    const stage = textCanvas.getBoundingClientRect();
    for (const type of ["pointerdown", "pointermove", "pointerup"]) {
      const offset = type === "pointerdown" ? 0 : 1;
      (offset ? node : button).dispatchEvent(
        new PointerEvent(type, {
          bubbles: true,
          isPrimary: true,
          pointerId: 66,
          clientX: rect.left + rect.width / 2 + dx * stage.width * offset,
          clientY: rect.top + rect.height / 2 + dy * stage.height * offset,
        }),
      );
    }
    await saved;
  }
  await seek(0.32);
  const titleBounds = copy(edit.extras.textOverlays[0].frame);
  await dragType({ kind: "text", handle: "", dx: 0, dy: -0.12 });
  await dragType({ kind: "text", handle: "se", dx: -0.23, dy: -0.02 });
  check(
    Math.abs(edit.extras.textOverlays[0].frame.y - titleBounds.y + 0.12) < 0.01 &&
      Math.abs(edit.extras.textOverlays[0].frame.width - titleBounds.width + 0.23) < 0.01,
  );
  await snapshot("Text");
  undo();
  await saved;
  undo();
  await saved;
  clearRange();
  showRange();
  const titleStrip = document.querySelector('[data-placed="text"]');
  const titleBox = titleStrip.getBoundingClientRect();
  const shiftTitle = ({ type, delta }) =>
    titleStrip.dispatchEvent(
      new PointerEvent(type, {
        bubbles: true,
        isPrimary: true,
        pointerId: 47,
        ctrlKey: true,
        clientX:
          titleBox.left +
          titleBox.width * 0.5 +
          (delta * $("markers").getBoundingClientRect().width) / railTime.length,
      }),
    );
  shiftTitle({ type: "pointerdown", delta: 0 });
  shiftTitle({ type: "pointermove", delta: 0.12 });
  shiftTitle({ type: "pointerup", delta: 0.12 });
  await saved;
  check(
    selectedPlaced()?.kind === "text" &&
      Math.abs(edit.extras.textOverlays[0].start - 0.22) < 0.015 &&
      Math.abs(edit.extras.textOverlays[0].end - 1.77) < 0.015,
  );
  await seek(0.36);
  $("split").click();
  await saved;
  check(edit.extras.textOverlays.length === 2 && Math.abs(edit.extras.textOverlays[1].start - 0.36) < 0.015);
  $("delete").click();
  await saved;
  check(edit.extras.textOverlays.length === 1 && edit.extras.textOverlays[0].end < 0.4);
  for (let i = 0; i < 3; i++) {
    undo();
    await saved;
  }
  check(
    edit.extras.textOverlays.length === 1 &&
      edit.extras.textOverlays[0].start === 0.1 &&
      edit.extras.textOverlays[0].end === 1.65,
  );
  clearRange();
  showRange();
  await seek(2);
  await until(() => $("titles").childElementCount === 1 && sceneId() === "pause");
  const isBlue = (x) => {
    const [r, g, b] = ctx.getImageData(x, 45, 1, 1).data;
    return b > 180 && r < 60 && g < 60;
  };
  async function checkFeeds({ blue, first }) {
    await until(() => {
      if (!$("frame").complete || !$("frame").naturalWidth) return false;
      ctx.drawImage($("frame"), 0, 0, 160, 90);
      return isBlue(blue) && !isBlue(first);
    });
  }
  if (playback.inputs["camera-2"]) {
    await seek(2.62);
    document.querySelector('[data-tab="layout"]').click();
    await until(() => document.querySelector('[data-scene="pair"]'));
    document.querySelector('[data-scene="pair"]').click();
    await until(() => $("secondCameraAngle"));
    await saved;
    check($("cameraAngle").value === "1" && $("secondCameraAngle").value === "2");
    await checkFeeds({ blue: 120, first: 40 });
    $("cameraAngle").value = "2";
    $("cameraAngle").dispatchEvent(new Event("change"));
    await saved;
    await until(() => $("secondCameraAngle").value === "1");
    await checkFeeds({ blue: 40, first: 120 });
    await snapshot("Angles");
    await openEditor(take);
    await seek(2.62);
    check(sceneId() === "pair" && angles().cameraAngle === 2 && angles().secondCameraAngle === 1);
    await checkFeeds({ blue: 40, first: 120 });
    await seek(2);
    await until(() => sceneId() === "pause");
  }
  const musicExport = await exportVideo();
  if (!musicExport?.outputPath) throw Error($("sheet").textContent);
  $("sheet").close();
  document.querySelector('[data-tab="audio"]').click();
  check(edit.extras.microphoneVolume === 0 && !edit.extras.music.muted);
  $("muteMusic").click();
  await saved;
  document.querySelector('[data-mute="microphone"]').click();
  await saved;
  $("cleanVoice").click();
  await saved;
  await until(() => !!voiceJob?.token || !!voiceJob?.error);
  if (voiceJob.error) throw voiceJob.error;
  check(voiceOptions().isEnabled && voiceOptions().enhancesVoice);
  document.querySelector('[data-noise="0.9"]').click();
  await saved;
  await until(() => !!voiceJob?.token);
  check(voiceOptions().strength === 0.9);
  const strongToken = voiceJob.token;
  document.querySelector('[data-noise="voiceIsolation"]').click();
  await saved;
  await until(() => !!voiceJob?.token || !!voiceJob?.error);
  if (voiceJob.error) throw voiceJob.error;
  check(voiceOptions().method === "voiceIsolation" && voiceJob.token !== strongToken);
  check((await exportVoice()) === voiceJob.token);
  $("undo").click();
  await saved;
  await until(() => voiceJob?.token === strongToken);
  check(voiceOptions().method === "noiseFilter");
  $("undo").click();
  await saved;
  await until(() => !!voiceJob?.token);
  check(voiceOptions().strength === 0.65);
  await seek(0);
  await togglePlay();
  document.querySelector('[data-listen="before"]').click();
  await until(() => voiceBefore);
  document.querySelector('[data-listen="after"]').click();
  await until(() => !voiceBefore);
  if (playing) await togglePlay();
  await seek(2.65);
  if (playback.inputs["camera-2"]) await checkFeeds({ blue: 40, first: 120 });
  await until(() => $("toast").hidden);
  $("voiceStatus").scrollIntoView({ block: "center" });
  await snapshot("Voice");
  document.querySelector('[data-listen="before"]').click();
  await until(() => voiceBefore);
  $("muteMusic").click();
  await saved;
  $("ducksMusic").click();
  await saved;
  const dips = await musicDucking(await exportVoice());
  check(dips.length === 1 && dips[0].start === 0 && dips[0].end > 1.95);
  $("ducksMusic").click();
  await saved;
  $("muteMusic").click();
  await saved;
  check(!voiceOptions().ducksMusic && edit.extras.music.muted && voiceBefore);
  document.querySelector('[data-tab="layout"]').click();
  await seek(2);
  const transition = async (choice) => {
    await until(() => document.querySelector(`[data-transition="${choice}"]`));
    document.querySelector(`[data-transition="${choice}"]`).click();
    await saved;
    check(selectedSection().transition.curve === choice);
  };
  await transition("glide");
  check(selectedSection().transition.duration === 0.55);
  await transition("quick");
  await seek(2.68);
  await transition("easeInOut");
  await openEditor(take);
  check(
    edit.extras.segments[0].transition.duration === 0.2 &&
      edit.extras.segments[1].transition.duration === 0.35,
  );
  await seek(2.92);
  if (playback.inputs["camera-2"]) await checkFeeds({ blue: 40, first: 120 });
  document.querySelector('[data-tab="audio"]').click();
  await until(() => document.querySelector('[data-listen="before"]'));
  document.querySelector('[data-listen="before"]').click();
  await until(() => voiceBefore);
  const saveVariant = async ({ format, audioQuality }) => {
    await exportSheet();
    $("exportAdvanced").open = true;
    for (const [key, value] of [
      ["container", format],
      ["sound", audioQuality],
    ]) {
      const current = $("saveVideo");
      document.querySelector(`#sheet [data-${key}="${value}"]`).click();
      await until(() => $("saveVideo") && $("saveVideo") !== current);
    }
    await saved;
    check(exportPreferences().format === format && exportPreferences().audioQuality === audioQuality);
    $("saveVideo").click();
    await until(() => $("revealExport") || $("retry"));
    if ($("retry") || !$("sheet").textContent.includes("export." + format))
      throw Error($("sheet").textContent);
    $("sheet").close();
  };
  await saveVariant({ format: "mov", audioQuality: "high" });
  if (playback.inputs["camera-2"]) {
    await seek(2.92);
    document.querySelector('[data-tab="layout"]').click();
    document.querySelector('[data-layout-pane="color"]').click();
    const gradeCamera = (n) => {
      $("gradeCamera").value = n === 1 ? "camera" : "camera-" + n;
      $("gradeCamera").dispatchEvent(new Event("change"));
    };
    const matchPixel = async ({ x, matches }) => {
      await until(() => {
        if (!$("frame").complete || !$("frame").naturalWidth) return false;
        ctx.drawImage($("frame"), 0, 0, 160, 90);
        return matches(Array.from(ctx.getImageData(x, 45, 1, 1).data).slice(0, 3));
      });
    };
    gradeCamera(2);
    document.querySelector('[data-color-tool="profile"]').click();
    $("gradeProfile").value = "appleLog";
    $("gradeProfile").dispatchEvent(new Event("change"));
    await saved;
    const custom = new DataTransfer();
    const cube = "LUT_3D_SIZE 2\n" + "0.9 0.1 0.63\n".repeat(8);
    custom.items.add(new File([cube], "Test pink.cube", { type: "text/plain" }));
    $("cubeFile").files = custom.files;
    $("cubeFile").dispatchEvent(new Event("change"));
    await until(
      () => currentGrade().lut?.name === "Test pink" || $("toast").getAttribute("role") === "alert",
    );
    await saved;
    check(currentGrade().sourceLook === "appleLog" && currentGrade().lut?.name === "Test pink");
    await matchPixel({ x: 40, matches: ([r, g, b]) => r > 180 && g < 70 && b > 115 });
    $("resetColor").click();
    await saved;
    await checkFeeds({ blue: 40, first: 120 });
    gradeCamera(1);
    document.querySelector('[data-look-id="mono"]').click();
    await saved;
    check(currentGrade().lut.lookID === "mono" && !edit.extras.cameraGrades["camera-2"]);
    const monochrome = ([r, g, b]) => r > 25 && Math.max(r, g, b) - Math.min(r, g, b) < 15;
    await matchPixel({ x: 120, matches: monochrome });
    await until(
      () =>
        all("[data-look-id] img").length === 16 && all("[data-look-id] img").every((img) => img.naturalWidth),
    );
    document.querySelector('[data-look-id="mono"]').scrollIntoView({ block: "center" });
    await snapshot("Color");
    document.querySelector('[data-compare="before"]').click();
    await matchPixel({ x: 120, matches: ([r, g, b]) => Math.max(r, g, b) - Math.min(r, g, b) > 36 });
    check(currentGrade().lut.lookID === "mono");
  }
  await saveVariant({ format: "m4v", audioQuality: "studio" });
  document.querySelector('[data-tab="audio"]').click();
  document.querySelector('[data-mute="microphone"]').click();
  await saved;
  $("muteMusic").click();
  await saved;
  if (playback.inputs["camera-2"]) {
    const selectFormat = async (layout) => {
      document.querySelector('[data-format="' + layout + '"]').click();
      await saved;
      check(layoutName() === layout);
    };
    const sourceFormat = layoutName();
    await seek(2.62);
    document.querySelector('[data-tab="layout"]').click();
    await selectFormat("Shorts 9:16");
    check(sceneId() === "pair" && edit.scene.canvasWidth === 360 && edit.scene.canvasHeight === 640);
    await chooseScene({ id: "panel" });
    await saved;
    check(sceneId() === "panel" && angles().cameraAngle === 2 && angles().secondCameraAngle === 1);
    change(() => {
      edit.extras.textOverlays[0].text = "Vertical title";
    });
    await saved;
    await seek(2.92);
    await until(() => !$("frame").hidden && $("frame").naturalHeight > $("frame").naturalWidth);
    await snapshot("Formats");
    const adjustCrop = async ({ key, apply }) => {
      $("crop" + key).click();
      await until(() => $("applySourceCrop") && !$("applySourceCrop").disabled);
      const area = $("cropArea"),
        picture = $("rawSource"),
        grip = area.querySelector('[data-grip="e"]');
      const frame = picture.getBoundingClientRect();
      check(frame.width > 100 && frame.height > 50);
      $("resetSourceCrop").click();
      const bounds = area.getBoundingClientRect();
      for (const type of ["pointerdown", "pointermove", "pointerup"]) {
        const down = type === "pointerdown";
        (down ? grip : area).dispatchEvent(
          new PointerEvent(type, {
            bubbles: true,
            isPrimary: true,
            pointerId: 133,
            clientX: bounds.right - (down ? 0 : bounds.width * 0.25),
            clientY: bounds.top + bounds.height / 2,
          }),
        );
      }
      check(Math.abs(area.getBoundingClientRect().width / bounds.width - 0.75) < 0.02);
      if (!apply) {
        $("cancelSourceCrop").click();
        return;
      }
      if (key === "screen") await snapshot("Crop");
      $("applySourceCrop").click();
      await saved;
      check(!$("sourceCrop") && Math.abs(currentScene()[key + "CropAmount"].x - 0.25) < 0.02);
    };
    const screenBefore = currentScene().screenCropAmount.x;
    await adjustCrop({ key: "screen", apply: false });
    check(currentScene().screenCropAmount.x === screenBefore);
    await adjustCrop({ key: "screen", apply: true });
    await adjustCrop({ key: "secondCamera", apply: true });
    check(currentScene().cameraCropAmount.x === 0 && edit.scene.screenCropAmount.x === screenBefore);
    await selectFormat("Square 1:1");
    check(edit.extras.textOverlays[0].text === "Test title" && sceneId() === "pair");
    change(() => {
      edit.extras.textOverlays[0].text = "Square title";
    });
    await saved;
    await openEditor(take);
    await seek(2.92);
    check(layoutName() === "Square 1:1" && edit.extras.textOverlays[0].text === "Square title");
    await selectFormat("Shorts 9:16");
    check(edit.extras.textOverlays[0].text === "Vertical title" && sceneId() === "panel");
    check(
      Math.abs(currentScene().secondCameraCropAmount.x - 0.25) < 0.02 &&
        Math.abs(currentScene().screenCropAmount.x - 0.25) < 0.02,
    );
    await selectFormat(sourceFormat);
    check(
      edit.extras.textOverlays[0].text === "Test title" && sceneId() === "pair" && angles().cameraAngle === 2,
    );
    await until(() => $("frame").naturalHeight < $("frame").naturalWidth);
    await checkFeeds({ blue: 40, first: 120 });
  }
  await showLibrary();
  check(voiceOptions().isEnabled && voiceOptions().enhancesVoice && !voiceBefore);
  check(
    metadata.exports.length === 5 &&
      metadata.exports.some((item) => item.format === "mov" && item.audioBitrate === 256000) &&
      metadata.exports.some((item) => item.format === "m4v" && item.audioBitrate === 320000) &&
      metadata.exports.every((item) => item.duration > 1.8 && item.height === 360),
  );
  const original = take.directory;
  document.querySelector('[data-detail="Exports"]').click();
  check(all('[id^="locateExport"]').length === 5 && all('[id^="shareVariant"]').length === 3);
  document.querySelector('[data-detail="Transcript"]').click();
  if (/country/i.test(transcript?.text || "")) {
    $("search").value = "COUNTRY";
    $("search").dispatchEvent(new Event("input"));
    await until(() => $("wholeTranscript") && document.querySelector(".moment mark"));
    const moment = transcriptMoments()[0];
    document.querySelector(".moment").click();
    await until(() => Math.abs(position - moment.time) < 0.06);
    check(/country/i.test(document.querySelector(".moment mark").textContent));
    $("wholeTranscript").click();
    await until(() => !filter && $("copyTranscript"));
  }
  $("import").click();
  await until(() => !busy && $("edit") && playback);
  if (!take.screenPath || take.directory === original || duration <= 1.8) {
    throw Error(
      "Imported project selection: " +
        JSON.stringify({
          recordings: library.map(({ id }) => id),
          selected: take?.id,
          duration,
          error: $("toast").textContent,
        }),
    );
  }
  check(take.screenPath && take.microphonePath && !take.cameraPath && duration < 2.2);
  const imported = take.directory;
  await browseFolder("");
  check(
    init.smoke &&
      library.length === 2 &&
      library.every((item) => [original, imported].includes(item.directory)),
  );
  const selectAll = () =>
    document.dispatchEvent(new KeyboardEvent("keydown", { key: "a", ctrlKey: true, bubbles: true }));
  selectAll();
  await until(() => $("bulkSize") && $("bulkSize").textContent !== "—");
  check(all(".bulkCard").length === 2 && $("bulkTime").textContent !== "—");
  await until(() => {
    const images = all(".bulkCard img");
    if (images.some((img) => img.dataset.error))
      throw Error("The new recording thumbnail could not be decoded");
    return images.every((img) => img.naturalWidth > 0) && $("toast").hidden;
  });
  await snapshot("Selection");
  $("removeProjects").click();
  $("sheet").querySelector("[data-close]").click();
  check(library.length === 2 && !removedBatch().length);
  $("removeProjects").click();
  $("confirmRemoval").click();
  await until(() => !busy && $("undoTrash") && $("first"));
  check(library.length === 0 && removedBatch().length === 2);
  $("libraryTrash").click();
  await until(() => all("[data-restore]").length === 2);
  $("sheet").close();
  $("undoTrash").click();
  await until(() => !busy && library.length === 2 && !removedBatch().length && $("edit") && playback);
  check(library.some((item) => item.directory === imported));
  await openEditor(library.find((item) => item.directory === imported));
  check($("allBackgrounds") && all("[data-look]").length === 4);
  const initialLook = fullBackdrop(),
    initialHistory = historyBack.length;
  const trial = document.querySelector('[data-look="tide"]');
  trial.dispatchEvent(new Event("pointerenter"));
  if (!matchMedia("(prefers-reduced-motion: reduce)").matches) await until(() => !!shownLook);
  trial.dispatchEvent(new Event("pointerleave"));
  check(!shownLook && fullBackdrop() === initialLook && historyBack.length === initialHistory);
  document.querySelector('[data-look="linen"]').click();
  await saved;
  check(
    currentBackground().id === "linen" &&
      currentScene().canvasPadding === 0.09 &&
      currentScene().screenShadowEnabled,
  );
  document.querySelector('[data-look="bloom"]').click();
  await saved;
  check(currentBackground().id === "bloom" && currentScene().canvasPadding === 0.065);
  undo();
  await saved;
  check(currentBackground().id === "linen");
  const photo = document.createElement("canvas");
  photo.width = 512;
  photo.height = 512;
  const paint = photo.getContext("2d");
  paint.fillStyle = "#25cfd3";
  paint.fillRect(0, 0, 256, 512);
  paint.fillStyle = "#e24670";
  paint.fillRect(256, 0, 256, 512);
  const blob = await new Promise((resolve) => photo.toBlob(resolve, "image/png"));
  $("allBackgrounds").click();
  const dropped = new DataTransfer();
  dropped.items.add(new File([blob], "Canvas sample.png", { type: "image/png" }));
  $("backgroundImage").files = dropped.files;
  $("backgroundImage").dispatchEvent(new Event("change"));
  await until(() => document.querySelector('[data-blurphoto="strong"]'));
  document.querySelector('[data-blurphoto="strong"]').click();
  await saved;
  check(fullBackdrop().startsWith("image:") && currentBackground().blur === "strong");
  const photoID = fullBackdrop();
  change(() => {
    edit.scene.canvasWidth = 640;
    edit.scene.canvasHeight = 360;
    config().exportHeight = 0;
    config().exportFps = 24;
    edit.extras.exportRecipe = { ...exportPreferences(), format: "mp4", changed: true };
  });
  await saved;
  await openEditor(take);
  check(fullBackdrop() === photoID && !metadata.missingBackgrounds?.length);
  await until(() => {
    if (!$("frame").complete || !$("frame").naturalWidth) return false;
    paint.drawImage($("frame"), 0, 0, 512, 512);
    const [r, g, b] = paint.getImageData(5, 5, 1, 1).data;
    const [red, green] = paint.getImageData(507, 5, 1, 1).data;
    return g > 130 && b > 130 && r < 100 && red > 140 && green < 120;
  });
  $("chooseImage").scrollIntoView({ block: "center" });
  await until(() => $("toast").hidden);
  await snapshot("Background");
  await exportVideo();
  if ($("retry") || !$("revealExport")) throw Error($("sheet").textContent);
  $("sheet").close();
  document.querySelector('[data-bg="nebula"]').click();
  await saved;
  check($("backgroundMotion") && !edit.extras.backgroundAnimated);
  $("backgroundMotion").click();
  await saved;
  check(edit.extras.backgroundAnimated && $("backgroundMotion")?.getAttribute("aria-checked") === "true");
  await exportVideo();
  if ($("retry") || !$("revealExport")) throw Error($("sheet").textContent);
  $("sheet").close();
  undo();
  await saved;
  undo();
  await saved;
  check(fullBackdrop() === photoID && !$("backgroundMotion"));
  await openEditor(library.find((item) => item.directory === original));
  check(metadata.exports.length === 5 && voiceOptions().enhancesVoice);
  Object.assign(prefs, { preview: false, devices: { screen: "", camera: "", mic: "", systemAudio: "" } });
  $("new").click();
  await until(() => page() === "capture" && $("record"));
  check(
    $("unpicked").childElementCount === 2 &&
      all("#scenes button").length === 4 &&
      $("record").disabled &&
      layoutName() === "Shorts 9:16",
  );
  await snapshot("Capture");
  const toolbarItem = ({ button, action }) => {
    $(button).click();
    const item = document.querySelector(`.studioMenu[open] [data-action="${action}"]`);
    check(item);
    item.click();
  };
  toolbarItem({ button: "showGuides", action: "grid" });
  toolbarItem({ button: "showGuides", action: "safe" });
  check($("guides").classList.contains("thirds") && !document.querySelector(".safeInset").hidden);
  const outputBox = document.querySelector(".captureConfig").getBoundingClientRect();
  const profilesBox = $("recordingProfiles").getBoundingClientRect();
  check(outputBox.right < profilesBox.left && $("layers").getBoundingClientRect().right <= innerWidth);
  await snapshot("Guides");
  if (init.floatingControls) {
    toolbarItem({ button: "recordVisibility", action: "show" });
    check(capturePayload().includesRecorderUI);
    toolbarItem({ button: "recordVisibility", action: "hide" });
    check(!capturePayload().includesRecorderUI);
  }
  toolbarItem({ button: "recordingProfiles", action: "create" });
  $("profileName").value = "Short tutorials";
  $("newProfile").requestSubmit();
  check(prefs.profiles.at(-1).snapshot.safeZones);
  toolbarItem({ button: "showGuides", action: "grid" });
  toolbarItem({ button: "showGuides", action: "safe" });
  check($("guides").hidden);
  toolbarItem({ button: "recordingProfiles", action: "profile" + (prefs.profiles.length - 1) });
  await until(() => !busy && $("showGuides") && !$("guides").hidden);
  check(prefs.guides && prefs.safeZones && $("record").disabled);
  toolbarItem({ button: "showGuides", action: "grid" });
  const setResolution = (edge) => {
    $("resolution").value = String(edge);
    $("resolution").dispatchEvent(new Event("change"));
  };
  setResolution(2160);
  check(edit.scene.canvasWidth === 2160 && edit.scene.canvasHeight === 3840);
  check(capturePayload().screenBitrate === 21600000);
  await chooseScene({ id: "screen", layout: "YouTube 16:9" });
  check(edit.scene.canvasWidth === 3840 && edit.scene.canvasHeight === 2160 && $("guides").hidden);
  await chooseScene({ id: "stack", layout: "Shorts 9:16" });
  check(!$("guides").hidden);
  toolbarItem({ button: "showGuides", action: "safe" });
  setResolution(1080);
  check(edit.scene.canvasWidth === 1080 && edit.scene.canvasHeight === 1920);
  const cameras = init.devices.camera;
  init.devices.camera = ["Front", "Side"].map((label) => ({ id: label, label }));
  capture.camera = "Front";
  inputs();
  $("addInputcamera").click();
  $("sourceItems").firstElementChild.click();
  check(capturePayload().extraCameraIds.join(",") === "Side");
  check(all("[data-hardware]").length === 2);
  $("addInputcamera").click();
  check($("findCamera") && $("sheet").open);
  $("sheet").close();
  const panel = document.querySelector('[data-hardware="1"]');
  panel.ontoggle = null;
  panel.open = true;
  const values = { autoFocus: 1, focus: 25, pan: 10, brightness: 45 };
  const writes = [];
  await cameraPanel({
    container: panel.querySelector(".column"),
    request: async ({ key, value }) => {
      if (key) {
        values[key] = value;
        writes.push(key);
      }
      return {
        width: 1920,
        height: 1080,
        controls: Object.entries(values).map(([name, value]) => ({
          key: name,
          value,
          min: 0,
          max: name === "autoFocus" ? 1 : 100,
          step: name === "autoFocus" ? 1 : 5,
          initial: name === "autoFocus" ? 1 : 25,
          locked: name === "focus" && !!values.autoFocus,
        })),
      };
    },
  });
  check($("usb-1-focus").disabled && !$("usb-1-contrast"));
  $("usb-1-autoFocus").click();
  await until(() => !$("usb-1-focus").disabled);
  $("usb-1-focus").value = "35";
  $("usb-1-focus").dispatchEvent(new Event("change"));
  await until(() => $("usb-1-focus")?.closest("label").querySelector("output").value === "35");
  check(values.focus === 35 && writes.join(",") === "autoFocus,focus");
  panel.querySelector(".resetImage").click();
  await until(() => $("usb-1-focus")?.disabled && values.brightness === 25);
  check(!writes.includes("pan") && values.focus === 25 && values.pan === 10);
  await chooseScene({ id: "pair" });
  check(sceneId() === "pair" && Math.abs(edit.scene.secondCameraFrame.y - 0.5) < 0.001);
  $("removeextracamera0").click();
  check(!edit.scene.secondCameraEnabled && !capturePayload().extraCameraIds.length);
  init.devices.camera = cameras;
  capture.camera = "";
  await syncScene();
  captureChrome();
  preview();
  const microphones = init.devices.mic;
  init.devices.mic = ["Desk", "Guest", "Headset"].map((label) => ({ id: label, label }));
  capture.mic = "Desk";
  inputs();
  $("addInputmic").click();
  check($("sourceItems").children.length === 2);
  $("sourceItems").firstElementChild.click();
  check(capturePayload().extraMicrophoneIds.join(",") === "Guest");
  $("extramic0").value = "Headset";
  $("extramic0").dispatchEvent(new Event("change"));
  check(capturePayload().extraMicrophoneIds.join(",") === "Headset");
  $("removeextramic0").click();
  check(!capturePayload().extraMicrophoneIds.length);
  capture.mic = "";
  init.devices.mic = microphones;
  inputs();
  if (init.privateDisplay) {
    $("choosescreen").click();
    await until(() => $("sourceItems")?.childElementCount);
    $("sheet").close();
  }
  $("back").click();
  await until(() => page() === "editor" && $("split") && !busy);
  if (init.privateDisplay) {
    const target = windowsHost
      ? (await native({ cmd: "devices" })).screen.find((item) => item.isTestSource && item.width === 640)?.id
      : "desktop";
    if (!target) throw Error("The isolated capture source is not available");
    Object.assign(prefs, {
      delay: 0,
      preview: true,
      recordingControls: "discreet",
      readsScreen: true,
      devices: { screen: target, camera: "", mic: "", systemAudio: "" },
    });
    $("new").click();
    await until(() => page() === "capture" && $("record") && !$("frame").hidden && $("frame").complete);
    $("setRegion").click();
    await until(() => $("useRegion") && !$("useRegion").disabled);
    check($("regionView").naturalWidth > $("regionView").naturalHeight);
    for (const [name, value] of Object.entries({ X: 96, Y: 80, Width: 320, Height: 180 })) {
      const field = $("area" + name);
      field.value = String(value);
      field.dispatchEvent(new Event("change"));
    }
    $("useRegion").click();
    check(!pickingArea && !$("sheet").open && $("resetRegion"));
    await until(() => !$("frame").hidden && $("frame").complete);
    check(capture.region?.width === 320 && capture.region?.height === 180);
    $("layers").click();
    $("canvasSize").value = "YouTube 16:9";
    $("canvasSize").dispatchEvent(new Event("change"));
    await until(() => $("frame").naturalHeight < $("frame").naturalWidth);
    $("canvasSize").value = "Shorts 9:16";
    $("canvasSize").dispatchEvent(new Event("change"));
    await until(() => $("frame").naturalHeight > $("frame").naturalWidth);
    check(!$("left").hidden && !$("inspector").hidden && $("stage").clientHeight > $("stage").clientWidth);
    const previousWindow = [innerWidth, innerHeight];
    check(init.floatingControls && preferredControls() === "discreet");
    $("record").click();
    await until(() => $("stop"));
    await until(
      () =>
        recordedSeconds >= 0.65 &&
        document.body.dataset.hud === "discreet" &&
        innerWidth === 352 &&
        innerHeight === 50,
    );
    check(!$("scenes").clientHeight && $("stop").getBoundingClientRect().right <= innerWidth);
    if (liveCall?.error || !$("toast").hidden)
      throw Error("Recording startup alert: " + (liveCall?.error || $("toast").textContent));
    await snapshot("Recording");
    await until(() => liveCall?.state.document?.recording && recordedSeconds >= 1.15);
    check((await native({ cmd: "liveScreen" })).jpeg?.length > 100);
    await markLiveMoment();
    await markLiveMoment();
    check(liveCall.state.document.marks.length === 1 && liveCall.state.document.marks[0].screenshot);
    $("pause").click();
    await until(() => paused && !$("pause").disabled);
    await new Promise((resolve) => setTimeout(resolve, 300));
    const pausedAt = recordedSeconds;
    await new Promise((resolve) => setTimeout(resolve, 350));
    check(Math.abs(recordedSeconds - pausedAt) < 0.1);
    $("toggleControls").click();
    await until(() => document.body.dataset.hud === "large" && innerWidth === 386 && innerHeight === 128);
    check($("scenes").clientHeight && $("scenes").getBoundingClientRect().bottom <= innerHeight);
    await snapshot("Scenes");
    $("showLiveNotes").click();
    await until(() => !$("livePanel").hidden && innerHeight === 472);
    document.querySelector('[data-call-tab="Notes"]').click();
    await until(() => document.querySelector("[data-call-image]")?.naturalWidth > 0);
    check(
      $("livePanel").getBoundingClientRect().bottom <= innerHeight &&
        $("stop").getBoundingClientRect().right <= innerWidth,
    );
    await snapshot("LiveNotes");
    $("showLiveNotes").click();
    await until(() => $("livePanel").hidden && innerHeight === 128);
    $("toggleControls").click();
    await until(() => document.body.dataset.hud === "discreet" && innerWidth === 352 && innerHeight === 50);
    check(!$("scenes").clientHeight && $("stop").getBoundingClientRect().right <= innerWidth);
    $("pause").click();
    await until(() => !paused && !$("pause").disabled);
    await until(
      () => recordedSeconds >= Math.max(1.3, pausedAt + 0.65) && $("elapsed").textContent !== "00:00",
    );
    $("stop").click();
    await until(() => page() === "editor" && $("split") && take.id !== "take-sample");
    await until(
      () => !$("frame").hidden && $("frame").complete && $("frame").naturalHeight > $("frame").naturalWidth,
    );
    await until(
      () =>
        !document.body.dataset.hud && innerWidth === previousWindow[0] && innerHeight === previousWindow[1],
    ).catch(() => {
      throw Error(
        `Expected ${previousWindow.join("x")} editor after recording, received ${innerWidth}x${innerHeight} in ${document.body.dataset.hud || page()}`,
      );
    });
    await snapshot("Returned");
    check(metadata.hasLiveNotes);
    $("editorNotes").click();
    await until(() => document.querySelector("#callSheet [data-call-image]")?.naturalWidth > 0);
    const marked = document.querySelector("#callSheet [data-call-time]");
    check(marked && Number(marked.dataset.callTime) > 0.6);
    check($("callSheet").querySelector(".callBody").scrollWidth <= $("callSheet").clientWidth);
    await snapshot("CallNotes");
    marked.click();
    await until(() => !$("sheet").open && position > 0.55);
    await seek(0);
    check(edit.scene.canvasHeight === 1920 && duration > 1);
    check(playback.inputs.screen.width === 320 && playback.inputs.screen.height === 180);
    document.querySelector('[data-tab="motion"]').click();
    if (!windowsHost || playback.hasPointer) {
      check(playback.hasPointer && $("smoothed") && $("cursorScale"));
      document.querySelector('[data-ink="mint"]').click();
      await saved;
      check(edit.extras.cursor.ink === "mint");
    }
    if (windowsHost) {
      const probe = document.createElement("canvas");
      probe.width = 9;
      probe.height = 16;
      const ctx = probe.getContext("2d");
      ctx.drawImage($("frame"), 0, 0, 9, 16);
      const [red, green, blue] = ctx.getImageData(4, 8, 1, 1).data;
      if (green < 100 || green - red < 50 || green - blue < 15)
        throw Error(`The test window did not appear in the saved recording (${red}, ${green}, ${blue})`);
    }
    console.log("Recorded and reopened a vertical desktop take through the capture controls");
    if (windowsHost || init.windowPair) await windowSmoke({ snapshot, check, until });
  }
  if (init.portraitTest) {
    await portraitSmoke({ snapshot, check, until });
    await exportSmoke({ snapshot, check, until });
    await locationsSmoke({ check, until });
    await batchImportSmoke({ check, until });
  }
  if (screenshotErrors.length) throw Error(screenshotErrors.join(", "));
  send({ nativeCommand: "studioReady", result: "ready" });
}

async function batchImportSmoke({ check, until }) {
  const count = library.length;
  const result = await importVideo({ batch: true });
  if (result.synced !== 2 || result.failed || result.directories?.length !== 2) {
    throw Error("Batch import did not find both cameras and one separate project " + JSON.stringify(result));
  }
  await until(() => take?.directory === result.takeDir && playback && library.length === count + 2);
  check(!take.screenPath && take.cameraPath && take.microphonePath && Math.abs(duration - 8) < 0.15);
  check(cameraChoices().length === 2 && cameraChoices()[1].label === "Room B");
  const imported = metadata.importedAngles;
  check(imported[0].method === "reference" && Math.abs(imported[1].offsetSeconds - 0.75) < 0.025);
  check(edit.extras.segments.length === 2 && edit.extras.segments[0].layout.secondCameraEnabled);
  const single = library.find((item) => item.directory === result.directories[1]);
  check(single?.title === "Silent" && single.screenPath && !single.microphonePath);
  const probe = async (timeSec) => {
    const { image } = await native({ cmd: "sourceFrame", ...project(), track: "camera-2", timeSec });
    const frame = new Image();
    frame.src = image;
    await frame.decode();
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 1;
    const context = canvas.getContext("2d");
    context.drawImage(frame, 0, 0, 1, 1);
    return context.getImageData(0, 0, 1, 1).data[2];
  };
  check((await probe(0.25)) < 50 && (await probe(1.25)) > 180);
  console.log("Imported two camera angles in sync and kept the silent video separate");
}
async function windowSmoke({ snapshot, check, until }) {
  const sources = (await native({ cmd: "devices" })).screen.filter(
    (item) => item.isWindow && (!windowsHost || item.isTestSource),
  );
  const first = sources.find((item) => item.label.endsWith("BlitzRecorder capture check"));
  const next = sources.find((item) => item.label.endsWith("BlitzRecorder second check"));
  check(first && next);
  Object.assign(prefs, {
    devices: { screen: first.id, camera: "", mic: "", systemAudio: "" },
    scene: null,
    layout: "YouTube 16:9",
    preview: true,
    readsScreen: false,
    followActiveWindow: false,
    recordingControls: "discreet",
    showLiveNotes: false,
  });
  await newRecording();
  await until(() => $("record") && !$("record").disabled && !$("frame").hidden && $("frame").complete);
  check($("followActive")?.getAttribute("aria-checked") === "false" && !capture.region);
  $("record").click();
  await until(
    () => recording && windowWatch && $("chooseWindow") && recordedSeconds > 0.8 && !changingControls,
  );
  check(windowWatch.current.id === first.id);
  if (!windowsHost) {
    await until(() => $("acceptWindow") && innerHeight === 97 && !changingControls);
    check(windowWatch.current.id === first.id && windowWatch.suggestion.id === next.id);
    $("keepWindow").click();
    await until(() => innerHeight === 50 && $("windowNotice").hidden && !changingControls);
  }
  $("chooseWindow").click();
  await until(() => !$("recordingWindows").hidden && innerHeight === 330 && !changingControls);
  const target = all("[data-window-choice]").find((button) => button.title === next.label);
  check(target && !target.disabled && $("stop").getBoundingClientRect().right <= innerWidth);
  check($("recordingWindows").getBoundingClientRect().bottom <= innerHeight + 1);
  await snapshot("Windows");
  if (windowsHost) target.click();
  else {
    $("followLive").click();
    $("closeWindows").click();
  }
  await until(() => windowWatch.current.id === next.id && !windowWatch.updating && !changingControls);
  const switched = recordedSeconds;
  await until(() => recordedSeconds > switched + 1.1);
  $("stop").click();
  await until(
    () =>
      page() === "editor" &&
      playback?.inputs?.screen?.width === 640 &&
      !$("frame").hidden &&
      $("frame").complete,
  );
  const frame = async (timeSec) => {
    const { image } = await native({ cmd: "sourceFrame", ...project(), track: "screen", timeSec });
    const img = new Image();
    img.src = image;
    await img.decode();
    const canvas = document.createElement("canvas");
    canvas.width = 32;
    canvas.height = 18;
    const context = canvas.getContext("2d");
    context.drawImage(img, 0, 0, 32, 18);
    return (x) => context.getImageData(x, 9, 1, 1).data;
  };
  const green = await frame(0.22),
    blue = await frame(duration - 0.42);
  check(green(16)[1] > 120 && green(16)[0] < 70);
  check(blue(16)[2] > 150 && blue(16)[1] < 90 && blue(1)[2] < 100);
  console.log("Switched between two live windows with different sizes and decoded both sources");
}

async function locationsSmoke({ check, until }) {
  const root = init.outputRoot;
  const isExample = (item) => folderName(item.directory) === "exports";
  await showLibrary();
  const original = library.length;
  check(!library.some(isExample));
  $("libraryLocations").click();
  await until(() => $("addLibraryFolder"));
  const button = $("addLibraryFolder");
  button.click();
  await until(() => button !== $("addLibraryFolder") && all("[data-location]").length === 2);
  check(library.length > original && library.some(isExample));
  check(init.outputRoot === root);
  $("sheet").close();
  await openEditor(library.find(isExample));
  await until(() => playback && isExample(take));
  check(metadata.exports.length === 4);
  await showLibrary();
  $("libraryLocations").click();
  await until(() => $("sheet").open && document.querySelector('[data-location-action="remove"]'));
  document.querySelector('[data-location-action="remove"]').click();
  await until(() => all("[data-location]").length === 1);
  check(library.length === original && !library.some(isExample) && init.outputRoot === root);
  $("sheet").close();
}

async function exportSmoke({ snapshot, check, until }) {
  const root = init.outputRoot;
  const item = { directory: [root, "checks", "portrait", "exports"].join(windowsHost ? "\\" : "/") };
  await openEditor(item);
  await until(() => playback && take.microphonePath && folderName(take.directory) === "exports");
  await chooseScene({ id: "screen", layout: wideLayout });
  change(() => {
    Object.assign(edit.scene, {
      screenFrame: { x: 0, y: 0, width: 1, height: 1 },
      canvasWidth: 512,
      canvasHeight: 288,
      screenContentMode: "fill",
      canvasPadding: 0,
      screenCornerRadius: 0,
      renderSettings: { ...defaults, exportFps: 24 },
    });
    edit.extras.microphoneVolume = 1;
    edit.extras.exportRecipe = { quality: "high", format: "mp4", playbackRate: 1 };
  });
  await saved;
  selectOutput(portraitLayout);
  await saved;
  change(() =>
    edit.extras.textOverlays.push({
      id: crypto.randomUUID(),
      start: 0,
      end: 1,
      text: "Only here",
      style: { ...defaultStyle("title"), color: "#ff00f5" },
      frame: textFrame("title"),
      fadeSeconds: 0,
    }),
  );
  await saved;
  selectOutput(wideLayout);
  await saved;
  check(!edit.extras.textOverlays.length);
  await exportSheet();
  const adjust = async (run) => {
    const button = $("saveVideo");
    run();
    await until(() => $("saveVideo") && button !== $("saveVideo"));
    await saved;
  };
  const submit = async () => {
    $("saveVideo").click();
    await until(() => $("retry") || $("revealExport"));
    if ($("retry")) throw Error($("sheet").textContent);
  };
  document.querySelector('#sheet [data-destination="reels"]').click();
  await until(() => $("reelsAction"));
  if (!$("reelsFiles")) throw Error($("sheet").textContent);
  check(all("[data-reels-file]").length === 2);
  check(document.querySelector('[data-reels-file="microphone"]'));
  check(document.querySelector('[data-reels-file="screen"]'));
  check($("reelsAction").textContent === "Connect to BlitzReels");
  check($("reelsPanel").scrollWidth <= $("reelsPanel").clientWidth);
  await snapshot("BlitzReels");
  document.querySelector('[data-reels-mode="video"]').click();
  await until(() => $("reelsFile"));
  check(!$("reelsFiles"));
  document.querySelector('#sheet [data-destination="link"]').click();
  await until(() => $("credential"));
  document.querySelector('#sheet [data-destination="file"]').click();
  await until(() => $("saveVideo"));
  await adjust(() => document.querySelector('[data-hero="maximum"]').click());
  check(config().exportHeight === 0 && config().exportFps === 24);
  await adjust(() => document.querySelector('[data-hero="compact"]').click());
  $("exportAdvanced").open = true;
  await adjust(() => {
    $("exportSpeed").value = 1.5;
    $("exportSpeed").dispatchEvent(new Event("change"));
  });
  check(exportPreferences().playbackRate === 1.5);
  for (const layout of [portraitLayout, "Square 1:1"]) {
    await adjust(() =>
      all("[data-extra-output]")
        .find((input) => input.dataset.extraOutput === layout)
        .click(),
    );
  }
  await adjust(() => $("changeExportFolder").click());
  check(
    init.outputRoot === root &&
      folderName(exportPage.folder) === "Copies" &&
      $("saveVideo").textContent.includes("3 videos"),
  );
  $("outputBody").scrollTop = $("outputBody").scrollHeight;
  await snapshot("Advanced");
  await submit();
  check(
    all(".completedExport").length === 3 && layoutName() === wideLayout && !edit.extras.textOverlays.length,
  );
  $("sheet").close();
  await exportSheet();
  check(!exportPage.folder && exportPage.additional.size === 0 && all("[data-reuse-output]").length === 3);
  $("exportAdvanced").open = true;
  await adjust(() => document.querySelector('#sheet [data-quality="proRes"]').click());
  check(exportPreferences().format === "mov" && !document.querySelector('#sheet [data-container="mp4"]'));
  await submit();
  check(all(".completedExport").length === 1 && $("sheet").textContent.includes("export.mov"));
  $("sheet").close();
  await openEditor(item);
  check(
    metadata.exports.length === 4 &&
      exportPreferences().quality === "proRes" &&
      exportPreferences().playbackRate === 1.5,
  );
  await exportSheet();
  $("exportHistory").open = true;
  await adjust(() =>
    all("[data-reuse-output]")
      .find((button) => metadata.exports[button.dataset.reuseOutput].quality === "compact")
      .click(),
  );
  check(exportPreferences().quality === "compact" && exportPreferences().format === "mp4");
  $("sheet").close();
}

async function portraitSmoke({ snapshot, check, until }) {
  const slash = windowsHost ? "\\" : "/";
  const item = { directory: [init.outputRoot, "checks", "portrait"].join(slash) };
  await speakersSmoke({ root: item.directory, snapshot, check, until });
  const longCall = await engine({ command: "openTake", directory: item.directory + slash + "long" });
  check(
    longCall.transcript.words.length === 18000 && longCall.transcript.words.at(-1).text === "example-17999",
  );
  check(JSON.stringify(longCall.transcript).length > 2 * 1024 * 1024);
  await openEditor(item);
  await until(() => take?.directory && folderName(take.directory) === "portrait" && playback && $("split"));
  await chooseScene({ id: "popout", layout: wideLayout });
  await saved;
  check(sceneId() === "popout");
  const full = { x: 0, y: 0, width: 1, height: 1 };
  change(() => {
    Object.assign(edit.scene, {
      screenFrame: full,
      cameraFrame: { ...full },
      cameraContentMode: "fill",
      screenContentMode: "fill",
      cameraShadowEnabled: false,
      screenShadowEnabled: false,
      canvasPadding: 0,
      cameraCornerRadius: 0,
      screenCornerRadius: 0,
      canvasWidth: 512,
      canvasHeight: 288,
      renderSettings: { ...defaults, exportFps: 24 },
    });
    edit.extras.segments = [
      { time: 0.5, layout: { ...extractLayout(edit.scene), cameraShape: "rectangle" } },
    ];
    edit.extras.exportRecipe = { ...exportPreferences(), format: "mp4" };
  });
  await saved;
  editor();
  const canvas = document.createElement("canvas");
  canvas.width = 128;
  canvas.height = 72;
  const ctx = canvas.getContext("2d", { willReadFrequently: true });
  async function checkPerson(removed) {
    await until(() => {
      if (!$("frame").complete || $("frame").naturalWidth !== 512) return false;
      ctx.drawImage($("frame"), 0, 0, 128, 72);
      const pixel = ({ x, y }) => ctx.getImageData(x, y, 1, 1).data;
      const isBlue = (c) => c[2] > 150 && c[2] - c[0] > 110;
      const face = pixel({ x: 78, y: 16 });
      return (
        isBlue(pixel({ x: 10, y: 8 })) &&
        isBlue(pixel({ x: 10, y: 39 })) === removed &&
        face[0] > 85 &&
        face[0] > face[2]
      );
    });
  }
  await checkPerson(false);
  await snapshot("Popout");
  await seek(0.75);
  await until(() => $("removeBackground") && sceneId() === "pip");
  $("removeBackground").click();
  await saved;
  check(cameraCutout() && !edit.extras.cameraCutoutEnabled);
  await checkPerson(true);
  $("removeBackground").scrollIntoView({ block: "center" });
  await snapshot("Cutout");
  await openEditor(item);
  await until(() => playback && edit.extras.segments.length === 1 && sceneId() === "popout");
  await checkPerson(false);
  await seek(0.75);
  await until(() => cameraCutout());
  await checkPerson(true);
  const movie = await exportVideo();
  check(folderName(movie.outputPath) === "export.mp4");
  $("sheet").close();
}

async function speakersSmoke({ root, snapshot, check, until }) {
  const slash = windowsHost ? "\\" : "/";
  const directory = root + slash + "voices";
  const request = { command: "openTake", directory };
  const raw = await engine(request);
  const speakers = raw.transcript.speakers;
  check(speakers.length === 2 && speakers.every((speaker) => speaker.voice?.duration >= 3));
  const turns = raw.transcript.segments;
  check(
    turns.length === 3 &&
      turns[0].speakerID === turns[2].speakerID &&
      turns[1].speakerID !== turns[0].speakerID,
  );
  await settings();
  document.querySelector('[data-pane="Speakers"]').click();
  await until(() => $("detectVoices"));
  await loadSpeakers(root);
  $("detectVoices").click();
  await until(() => all("[data-voice-row]").length === 2);
  const voice = voiceReview.found[0];
  const clip = await engine({
    command: "voiceLibrary",
    action: "previewRecording",
    ...voiceRecording(voice),
  });
  check(clip.audio.length > 96000);
  const context = new OfflineAudioContext(1, 16000, 16000);
  const sample = voiceBuffer({ audio: context, base64: clip.audio });
  check(sample.duration > 3 && sample.getChannelData(0).some((value) => Math.abs(value) > 0.01));
  await snapshot("Speakers");
  document.querySelector("[data-name-voice]").click();
  $("profileName").value = "Jamie";
  $("updateSpeaker").requestSubmit();
  await until(() => !$("sheet").open && !!document.querySelector("[data-forget-voice]"));
  const profiles = await engine({ command: "voiceLibrary", action: "list" });
  const profile = profiles.speakers.find((item) => item.name === "Jamie");
  check(profile?.duration > 3 && profile.samples === 1);
  const copy = await engine({ command: "voiceLibrary", action: "preview", id: profile.id });
  check(clip.audio === copy.audio);
  const updated = await engine(request);
  check(updated.transcript.speakers[0].name === "Jamie");
  document.querySelector("[data-name-voice]").click();
  $("profileName").value = "Jamie R.";
  $("updateSpeaker").requestSubmit();
  await until(() => !$("sheet").open && $("speakerLibrary").textContent.includes("Jamie R."));
  document.querySelector("[data-forget-voice]").click();
  $("updateSpeaker").requestSubmit();
  await until(() => !$("sheet").open && !document.querySelector("[data-forget-voice]"));
  check((await engine({ command: "voiceLibrary", action: "list" })).speakers.length === 0);
}

async function phoneSmoke({ check, until, snapshot }) {
  Object.assign(prefs, {
    preview: true,
    automaticSpeech: false,
    devices: { camera: "", screen: "", mic: "", systemAudio: "" },
    layout: "YouTube 16:9",
    fps: 30,
    delay: 0,
    recordingControls: "window",
  });
  await settings();
  document.querySelector('[data-pane="iPhone Camera"]').click();
  await until(() => $("phoneDirect"));
  $("phoneDirect").open = true;
  $("phoneHost").value = "127.0.0.1";
  $("phonePort").value = init.phoneTestPort;
  $("phoneAddress").requestSubmit();
  await until(() => $("phoneCode") || $("phoneError")?.textContent);
  if (!$("phoneCode")) throw Error($("phoneError").textContent);
  $("phoneCode").value = "457821";
  $("pairCode").requestSubmit();
  await until(
    () =>
      $("phoneUse") &&
      !$("phoneUse").disabled &&
      $("phonePreview").naturalWidth === 320 &&
      document.querySelector("[data-phone-panel]"),
  );
  $("phoneScript").value = "Read this on the iPhone.";
  $("phoneScript").dispatchEvent(new Event("input"));
  document.querySelector('[data-phone-size="large"]').click();
  document.querySelector('[data-phone-panel="advanced"]').click();
  const focus = $("phone_focusMode");
  focus.value = "manual";
  focus.dispatchEvent(new Event("change"));
  await until(() => $("phone_focusPosition"));
  check(phoneCamera.status.settings.focusMode === "manual");
  await snapshot("iPhone");
  $("phoneUse").click();
  await until(
    () =>
      page() === "capture" &&
      $("record") &&
      !$("record").disabled &&
      !$("frame").hidden &&
      $("frame").complete,
  );
  check(isPhone(capture.camera) && !capture.screen);
  $("record").click();
  await until(
    () => recording && $("stop") && recordedSeconds >= 1.15 && liveMonitor?.ready && $("frame").complete,
  );
  for (const tile of $("scenes").querySelectorAll(".choice")) {
    const art = tile.querySelector(".picture").getBoundingClientRect();
    const box = tile.getBoundingClientRect();
    check(art.width >= 14 && art.left >= box.left && art.right <= box.right);
  }
  check(phoneCamera.active.angle === 1 && phoneCamera.status.bound);
  check(!$("frame").hidden && $("frame").complete && $("frame").naturalWidth > $("frame").naturalHeight);
  check($("navTime").textContent === $("studioTime").textContent && $("studioTime").textContent !== "00:00");
  await snapshot("WindowRecording");
  $("stop").click();
  await until(() => page() === "editor" && $("split") && !$("frame").hidden && $("frame").complete);
  if (phoneCamera.status.phase !== "imported")
    throw Error(phoneCamera.status.error || phoneCamera.status.phase);
  check(playback.inputs.camera.width === 640 && playback.inputs.camera.height === 360 && duration >= 0.9);
  await snapshot("PhoneEditor");
  await phoneRequest({ action: "disconnect" });
}
