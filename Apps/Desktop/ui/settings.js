"use strict";

const accents = {
  Mint: ["#17ffa6", "#00ad73"],
  Sky: ["#4dc2ff", "#0085e6"],
  Indigo: ["#6b7dff", "#4d5cf0"],
  Violet: ["#ad78ff", "#8530f0"],
  Pink: ["#ff6bb8", "#e02e85"],
  Graphite: ["#dbdee6", "#383b45"],
};
const systemLight = matchMedia("(prefers-color-scheme: light)");
function applyAppearance() {
  const appearance = prefs.mode || "Dark";
  const light = appearance === "Light" || (appearance === "Automatic" && systemLight.matches);
  const theme = accents[prefs.accent] || accents.Mint;
  const root = document.documentElement;
  root.dataset.mode = light ? "light" : "dark";
  root.dataset.tint = prefs.tint || "Neutral";
  root.dataset.accent = prefs.accent || "Mint";
  root.dataset.finish = prefs.finish || "Glow";
  root.style.setProperty("--accent", theme[Number(light)]);
  root.style.setProperty(
    "--on-accent",
    light || ["Indigo", "Violet"].includes(prefs.accent) ? "white" : "#101113",
  );
}
systemLight.addEventListener("change", applyAppearance);

function updatePaneWidth() {
  const isCapture = page() === "capture";
  const id = isCapture ? "captureWidth" : "inspectorWidth";
  const host = $("workspace").clientWidth;
  const minimum = isCapture ? 336 : 309;
  const maximum = Math.max(210, Math.min(isCapture ? 524 : 637, host - (isCapture ? 620 : 429)));
  const width = clamp({
    value: prefs[id] || (isCapture ? 384 : 357),
    min: Math.min(minimum, maximum),
    max: maximum,
  });
  document.body.style.setProperty("--inspector", width + "px");
  const divider = $("paneDivider");
  divider.setAttribute("aria-valuenow", width);
  divider.setAttribute("aria-valuemin", Math.min(minimum, maximum));
  divider.setAttribute("aria-valuemax", maximum);
  const height = clamp({
    value: prefs[timelineHeightKey()] || Math.min(sourceTracksHidden() ? 380 : 430, innerHeight * 0.49),
    min: 180,
    max: Math.min(600, innerHeight - 256),
  });
  document.body.style.setProperty("--track-height", height + "px");
}
function bindPaneResize() {
  const divider = $("paneDivider");
  const key = () => (page() === "capture" ? "captureWidth" : "inspectorWidth");
  function resize(value) {
    prefs[key()] = clamp({
      value,
      min: Number(divider.getAttribute("aria-valuemin")),
      max: Number(divider.getAttribute("aria-valuemax")),
    });
    updatePaneWidth();
  }
  window.addEventListener("resize", updatePaneWidth);
  divider.onpointerdown = (event) => {
    divider.setPointerCapture(event.pointerId);
    const start = $("inspector").getBoundingClientRect().right;
    divider.onpointermove = (move) => resize(start - move.clientX);
  };
  divider.onlostpointercapture = () => {
    divider.onpointermove = null;
    storePrefs();
  };
  divider.onkeydown = (event) => {
    if (!["ArrowLeft", "ArrowRight"].includes(event.key)) return;
    event.preventDefault();
    event.stopPropagation();
    resize($("inspector").offsetWidth + (event.key === "ArrowLeft" ? 12 : -12));
    storePrefs();
  };
  divider.ondblclick = () => {
    delete prefs[key()];
    updatePaneWidth();
    storePrefs();
  };
}
const panes = [
  ["Appearance", "color", "Theme, accent, tint, finish and workspace"],
  ["Permissions", "shield", "Screen, camera, microphone and system audio"],
  ["About", "info", "BlitzRecorder and keyboard shortcuts"],
  ["Recording", "camera", "Profiles, countdown and controls"],
  ["Files & Quality", "file", "Save location, aspect ratio and frame rate"],
  ["Transcription", "text", "Local speech recognition and subtitles"],
  ["Speakers", "mic", "Familiar voices, recognized across your recordings."],
  ["iPhone Camera", "phone", "Pair your iPhone, check its connection, and adjust the camera."],
  ["Accounts", "link", "Share videos and sign in"],
  ["Integrations", "terminal", "Connect AI clients and BlitzReels"],
];
const videoFormats = ["mov", "mp4", "m4v"].map((id) => ({ id, label: id.toUpperCase() }));
const audioQualities = [
  { id: "standard", label: "Normal", kbps: 192 },
  { id: "high", label: "High", kbps: 256 },
  { id: "studio", label: "Studio", kbps: 320 },
];
const resolutions = [720, 1080, 1440, 2160].map((id) => ({ id, label: id === 2160 ? "4K" : id + "p" }));
function recordingQuality() {
  const edge = resolutions.find((item) => item.id === prefs.resolution)?.id || 1080;
  const fps = prefs.fps || 30;
  const index = resolutions.findIndex((item) => item.id === edge);
  const automatic = (fps > 30 ? [7.5, 12, 20, 35] : [5, 8, 14, 24])[index];
  const camera = (fps > 30 ? [5, 8, 12, 18] : [4, 6, 9, 14])[index];
  const target = prefs.videoMbps ? clamp({ value: prefs.videoMbps, min: 2, max: 80 }) : automatic;
  const factor = clamp({ value: target / automatic, min: 0.5, max: 2.5 });
  const label = resolutions[index].label;
  const vertical = (prefs.layout || layouts[0].id) === layouts[0].id;
  return {
    edge,
    fps,
    automatic,
    label,
    format: videoFormats.find((file) => file.id === prefs.outputFormat)?.id || "mov",
    audioQuality: audioQualities.find((level) => level.id === prefs.audioQuality)?.id || "standard",
    videoBitrate: Math.round(target * 1e6),
    screenBitrate: Math.round(automatic * 1e6 * factor * (vertical ? 0.9 : 1)),
    cameraFloor: Math.round(camera * 1e6 * factor),
    cameraScale: factor,
  };
}
function canvasSize({ edge, layout }) {
  const wide = 2 * Math.round((edge * 8) / 9);
  return {
    canvasWidth: layout === layouts[1].id ? wide : edge,
    canvasHeight: layout === layouts[0].id ? wide : edge,
  };
}
function recordingEstimate({ quality, keys }) {
  const video =
    (keys.includes("screen") ? quality.screenBitrate : 0) +
    (keys.includes("camera") ? quality.cameraFloor * (1 + (prefs.extraDevices?.camera?.length || 0)) : 0);
  const sound =
    (keys.includes("mic") ? 1 + (prefs.extraDevices?.mic?.length || 0) : 0) +
    Number(keys.includes("systemAudio"));
  const bytes = ((video + sound * 192000) * 60) / 8;
  return bytes
    ? `<span class="spaceEstimate">${icon("folder")} ≈ ${(bytes / 1e6).toFixed(1)} MB/min</span>`
    : "";
}
let preferencesTab = "Recording";
function settingRow({ title, detail = "", body }) {
  return `<div class="line preferenceRow"><div class="column grow"><b>${esc(title)}</b>${detail ? `<small>${esc(detail)}</small>` : ""}</div>${body}</div>`;
}
function switchButton({ id, title, checked }) {
  return `<button class="switch ${checked ? "on" : ""}" role="switch" id="${id}" aria-checked="${checked}" aria-label="${esc(title)}"></button>`;
}
function privacyExample(id) {
  if (id === "includeCursor")
    return `<span class="privacyExample" aria-hidden="true"><svg viewBox="0 0 68 42"><path d="M8 32 Q45 14 56 13" fill="none" stroke="currentColor" stroke-width="1.8"/>
    <path d="M40 11l1 14 3-4 4 6 3-2-4-6 5-1Z" stroke="#fff" fill="#121216" stroke-width="1.1"/></svg></span>`;
  if (id === "hideToolbar")
    return '<span class="privacyExample address" aria-hidden="true"><i></i><i></i><i></i><b></b></span>';
  return "";
}
function preferenceToggle({ id, title, detail, checked }) {
  const example = privacyExample(id);
  if (example)
    return `<div class="line preferenceRow">${example}<div class="column grow"><b>${esc(title)}</b><small>${esc(detail)}</small></div>${switchButton({ id, title, checked })}</div>`;
  return settingRow({
    title,
    detail,
    body: switchButton({ id, title, checked }),
  });
}
function choicePref({ key, values, fallback }) {
  return segment({
    key: "pref" + key.toLowerCase(),
    values: values.map((id) => ({ id, label: id })),
    value: prefs[key] || fallback,
  });
}
function showPane(tab) {
  preferencesTab = tab;
  all("[data-pane]").forEach((el) => el.classList.toggle("active", el.dataset.pane === tab));
  const content = $("paneContent");
  const profile = prefs.profiles || [];
  const group = (...rows) => `<div class="prefGroup">${rows.join("")}</div>`;
  const heading = (title) => `<h3>${title}</h3>`;
  const link = ({ id, title, glyph }) => `<button id="${id}">${icon(glyph)}${title}</button>`;
  const aspect = layouts.find(({ id }) => id === prefs.layout) || layouts[0];
  const quality = recordingQuality();
  const fps = quality.fps;
  let markup = "";
  if (tab === "Recording") {
    const keys = ["screen", "camera", "mic", "systemAudio"].filter((key) => prefs.devices?.[key]);
    const summary = keys
      .map(
        (key) =>
          icon({ systemAudio: "audio" }[key] || key) +
          esc({ screen: "Screen", camera: "Camera", mic: "Mic", systemAudio: "System audio" }[key]),
      )
      .join("");
    markup =
      group(
        `<div class="line"><strong>Your next recording</strong>${link({ id: "quality", glyph: "tune", title: "Files &amp; Quality" })}</div>
      <div class="metrics">${[
        ["Resolution", quality.label],
        ["Frame rate", fps + " fps"],
        ["Format", quality.format.toUpperCase()],
        ["Aspect ratio", aspect.id.split(" ").at(-1)],
      ]
        .map(([label, value]) => `<div class="column"><small>${label}</small><strong>${value}</strong></div>`)
        .join("")}</div>
      <div class="row summary">${summary || "Choose inputs in Studio"}${recordingEstimate({ quality, keys })}</div>`,
        settingRow({
          title: "Recording profiles",
          detail: "Reuse this setup with your current devices and folder.",
          body: link({ id: "saveProfile", glyph: "plus", title: "Save profile…" }),
        }),
        ...profile.map((item, index) =>
          settingRow({
            title: item.title,
            detail: item.layout + " · " + item.fps + " fps",
            body: `<button data-load="${index}">Use</button><button data-remove="${index}" class="quiet" title="Remove profile">${icon("trash")}</button>`,
          }),
        ),
      ) +
      heading("Before recording") +
      group(
        init.floatingControls || init.devices.screen.some((item) => item.id === "portal")
          ? preferenceToggle({
              id: "includesRecorderUI",
              title: "Record BlitzRecorder UI",
              detail: init.floatingControls
                ? "Include the app and recording controls in display recordings."
                : "Show controls on shared screens. With this off, reopen BlitzRecorder to pause or stop.",
              checked: prefs.includesRecorderUI === true,
            })
          : "",
        preferenceToggle({
          id: "preview",
          title: "Live preview",
          detail: "Preview camera and screen before you start recording.",
          checked: enabledPreview(),
        }),
        settingRow({
          title: "Countdown",
          detail: "Press Esc to cancel the countdown.",
          body: segment({
            key: "delay",
            value: prefs.delay ?? 3,
            values: [0, 3, 5, 10].map((id) => ({ id, label: id ? id + " s" : "Off" })),
          }),
        }),
      ) +
      heading("Cursor & privacy") +
      group(
        preferenceToggle({
          id: "includeCursor",
          title: "Include cursor",
          detail: "Keep pointer movement visible in the editor.",
          checked: prefs.includeCursor !== false,
        }),
        preferenceToggle({
          id: "hideToolbar",
          title: "Blur browser tabs and address bar",
          detail: "Hide the top of your screen in previews and exports.",
          checked: !!prefs.hideToolbar,
        }),
      ) +
      heading("During recording") +
      group(
        settingRow({
          title: "Recording controls",
          detail: init.floatingControls
            ? "Float the timer and controls over your work or hide them."
            : "Minimize the window or keep the controls in BlitzRecorder.",
          body: picker({
            id: "recordingControls",
            label: "Recording controls",
            value: preferredControls(),
            values: recordingModes(),
          }),
        }),
        init.shortcutPortal
          ? settingRow({
              title: "Desktop shortcuts",
              detail: prefs.portalShortcuts
                ? init.desktopKeys?.controls
                  ? `${init.desktopKeys.controls} shows or hides the controls.`
                  : "Active only while recording."
                : "Ask your desktop to enable stop and show controls while recording.",
              body: `<button id="bindPortalShortcuts">${prefs.portalShortcuts ? "Disable" : "Enable…"}</button>`,
            })
          : "",
        settingRow({
          title: "Shortcuts",
          detail: init.canStopGlobally
            ? `${init.desktopKeys?.stop || "Ctrl Shift R"} stops recording from any window.`
            : "Return to BlitzRecorder to pause or stop.",
          body: link({ id: "hotkeys", glyph: "keys", title: "Shortcuts" }),
        }),
      );
  } else if (tab === "Files & Quality") {
    markup =
      heading("Storage") +
      group(
        settingRow({
          title: "Recordings folder",
          detail: init.outputRoot,
          body:
            link({ id: "openFolder", title: "Show folder", glyph: "folder" }) +
            '<button id="chooseFolder">Change…</button>',
        }),
        settingRow({
          title: "Library folders",
          detail: "Browse recordings from other folders and drives.",
          body: link({ id: "reviewFolders", title: "Review folders", glyph: "drive" }),
        }),
      ) +
      heading("Quality") +
      group(
        settingRow({
          title: "Resolution",
          detail: "Canvas and default export size. Source tracks keep their original detail.",
          body: segment({ key: "resolution", value: quality.edge, values: resolutions }),
        }),
        settingRow({
          title: "Frame rate",
          detail: "Requested rate for new recordings.",
          body: segment({
            key: "fps",
            value: fps,
            values: [24, 30, 60].map((id) => ({ id, label: id + " fps" })),
          }),
        }),
        settingRow({
          title: "Aspect ratio",
          detail: "Set the canvas for new recordings.",
          body: segment({ key: "defaultlayout", value: aspect.id, values: layouts }),
        }),
        settingRow({
          title: "Video format",
          detail: "Default export for new recordings. Watch links use MP4.",
          body: segment({ key: "container", value: quality.format, values: videoFormats }),
        }),
        settingRow({
          title: "Audio quality",
          detail:
            "AAC · " +
            audioQualities.find((level) => level.id === quality.audioQuality).kbps +
            " kbps in exports",
          body: segment({ key: "sound", value: quality.audioQuality, values: audioQualities }),
        }),
        settingRow({
          title: "Video bitrate",
          detail: quality.videoBitrate / 1e6 + " Mbps · for new recordings",
          body: segment({
            key: "bitrate",
            value: prefs.videoMbps ? "custom" : "automatic",
            values: [
              { id: "automatic", label: "Auto" },
              { id: "custom", label: "Custom" },
            ],
          }),
        }),
        prefs.videoMbps
          ? slider({
              id: "videoMbps",
              label: "Custom bitrate",
              min: 2,
              max: 80,
              step: 0.5,
              value: prefs.videoMbps,
              unit: " Mbps",
            })
          : "",
        settingRow({
          title: "Source files",
          detail: "Screen, cameras, microphones and system audio are saved on separate tracks.",
          body: "",
        }),
      );
  } else if (tab === "Appearance") {
    markup =
      group(
        settingRow({
          title: "Appearance",
          body: choicePref({ key: "mode", values: ["Automatic", "Light", "Dark"], fallback: "Dark" }),
        }),
        settingRow({
          title: "Accent",
          body: `<div class="row accents">${Object.entries(accents)
            .map(
              ([name, [color]]) =>
                `<button data-prefaccent="${name}" title="${name}" aria-label="${name}" aria-pressed="${(prefs.accent || "Mint") === name}" style="background:${color}"></button>`,
            )
            .join("")}</div>`,
        }),
        settingRow({
          title: "Finish",
          body: choicePref({ key: "finish", values: ["Matte", "Satin", "Glow"], fallback: "Glow" }),
        }),
        settingRow({
          title: "Surface tint",
          body: choicePref({ key: "tint", values: ["Neutral", "Cool", "Warm"], fallback: "Neutral" }),
        }),
        settingRow({
          title: "Silver",
          detail: "Graphite accent, satin finish and neutral surfaces.",
          body: '<button id="silver">Use Silver</button>',
        }),
      ) +
      heading("Workspace") +
      group(
        settingRow({
          title: "Pane sizes",
          detail: "Restore the sidebar, inspector and timeline to their original sizes.",
          body: '<button id="resetPanes">Reset</button>',
        }),
      );
  } else if (tab === "Permissions") {
    markup =
      group(
        ...Object.entries({
          screen: "Screen",
          camera: "Camera",
          mic: "Microphone",
          systemAudio: "System audio",
        }).map(([key, title]) =>
          settingRow({
            title,
            detail: init.devices?.[key]?.map((item) => item.label).join(" · ") || "No devices found",
            body: "",
          }),
        ),
      ) +
      `<div class="row">${link({ id: "refreshDevices", title: "Refresh devices", glyph: "refresh" })}</div>`;
  } else if (tab === "Transcription") {
    markup = group(
      preferenceToggle({
        id: "automaticSpeech",
        title: "Transcribe automatically",
        detail: "Create a transcript and title after each recording. Audio stays on this device.",
        checked: hasAutomaticSpeech(),
      }),
      preferenceToggle({
        id: "liveNotes",
        title: "Live notes while recording",
        detail: "Transcribe the microphone and system audio during recording. Show notes with Ctrl+Alt+N.",
        checked: prefs.liveNotes !== false,
      }),
      preferenceToggle({
        id: "readsScreen",
        title: "Read the screen for notes",
        detail: "Save text from the recorded screen and screenshots at marked moments. Requires live notes.",
        checked: prefs.readsScreen === true,
      }),
      '<div class="preferenceRow" id="notesModelList"></div>',
      '<div class="preferenceRow" id="speechModelList"></div>',
      settingRow({
        title: "Audio source",
        detail:
          "Automatic transcribes the microphone and system audio separately, then combines them in time order.",
        body: picker({
          id: "speechSource",
          label: "Audio source",
          value: prefs.speechSource || "auto",
          values: [
            { id: "auto", label: "Automatic" },
            { id: "microphone", label: "Microphone" },
            { id: "systemAudio", label: "System audio" },
          ],
        }),
      }),
      settingRow({
        title: "Spoken language",
        detail: "Choose the language for short clips or recordings with background sound.",
        body: picker({
          id: "speechLanguage",
          label: "Spoken language",
          value: prefs.speechLanguage || "auto",
          values: speechLanguages,
        }),
      }),
      settingRow({
        title: "Speaker count",
        detail: "Choose two for a one-on-one call or interview.",
        body: segment({
          key: "pref-speaker-count",
          value: prefs.speakerCount || "automatic",
          values: [
            { id: "automatic", label: "Automatic" },
            { id: "two", label: "2 speakers" },
          ],
        }),
      }),
      `<div class="column preferenceRow"><label for="speechVocabulary"><b>Names and vocabulary</b></label>
       <small>Whisper uses these spellings as hints. Separate terms with commas.</small>
       <textarea id="speechVocabulary" rows="3" maxlength="3200" placeholder="BlitzRecorder, Montréal">${esc(prefs.speechVocabulary)}</textarea></div>`,
    );
  } else if (tab === "Speakers") {
    markup = `<div class="column" id="speakerLibrary" aria-live="polite"></div>`;
  } else if (tab === "iPhone Camera") {
    markup = '<div id="phonePane"></div>';
  } else if (tab === "Accounts") {
    markup = group(
      settingRow({
        title: "Shared videos",
        detail: "Sign in with email to upload an exported video or manage watch links.",
        body: link({ id: "manageSharing", glyph: "link", title: "Shared videos" }),
      }),
    );
  } else if (tab === "Integrations") {
    markup = group(
      settingRow({
        title: "Agents",
        detail: "Let an AI client read local recordings through MCP.",
        body: link({ id: "configureAI", glyph: "terminal", title: "Connect a client" }),
      }),
      settingRow({
        title: "BlitzReels",
        detail: "Edit and publish your recordings.",
        body: link({ id: "launchReels", glyph: "send", title: "Manage connection" }),
      }),
    );
  } else {
    markup = group(
      `<div class="row"><img alt="" src="../AppIcon.png" width="56" height="56"><div class="column"><h2>BlitzRecorder</h2><small>${windowsHost ? "Windows" : "Linux"}</small></div></div>`,
      settingRow({
        title: "Keyboard shortcuts",
        body: link({ id: "hotkeys", glyph: "keys", title: "View shortcuts" }),
      }),
    );
  }
  const top = content.scrollTop;
  content.innerHTML = `<h1>${esc(tab)}</h1><p>${esc(panes.find(([label]) => label === tab)[2])}</p>${markup}`;
  content.scrollTop = top;
  stopSpeakerSample();
  if (tab === "iPhone Camera") showPhonePage();
  if (tab === "Speakers") loadSpeakers(init.outputRoot).catch(failure);
  if (tab === "Transcription") {
    showSpeechModels();
    loadNotesModel({ action: "list" }).catch(failure);
    refreshSpeechModels({ action: "list", model: "" }).catch(failure);
  } else chosenModel = "";
  const refresh = () => {
    storePrefs();
    applyAppearance();
    showPane(tab);
  };
  function bind({ id, run }) {
    if ($(id)) click({ id, run });
  }
  for (const key of ["mode", "accent", "finish", "tint"]) {
    all("[data-pref" + key + "]").forEach((el) => {
      el.onclick = () => {
        prefs[key] = el.dataset["pref" + key];
        refresh();
      };
    });
  }
  for (const button of all("[data-pref-speaker-count]"))
    button.onclick = () => {
      prefs.speakerCount = button.dataset.prefSpeakerCount;
      storePrefs();
      for (const choice of all("[data-pref-speaker-count]")) {
        choice.classList.toggle("active", choice === button);
        choice.setAttribute("aria-pressed", String(choice === button));
      }
    };
  for (const id of ["speechLanguage", "speechSource", "recordingControls"]) {
    if ($(id))
      $(id).onchange = () => {
        prefs[id] = $(id).value;
        storePrefs();
      };
  }
  if ($("speechVocabulary"))
    $("speechVocabulary").oninput = () => {
      prefs.speechVocabulary = $("speechVocabulary").value;
      storePrefs();
    };
  for (const id of [
    "preview",
    "hideToolbar",
    "includeCursor",
    "includesRecorderUI",
    "automaticSpeech",
    "liveNotes",
    "readsScreen",
  ])
    bind({
      id,
      run: () => {
        prefs[id] = $(id).getAttribute("aria-checked") !== "true";
        refresh();
      },
    });
  all("[data-bitrate]").forEach(
    (button) =>
      (button.onclick = () => {
        if (button.dataset.bitrate === "custom") prefs.videoMbps = quality.videoBitrate / 1e6;
        else delete prefs.videoMbps;
        refresh();
      }),
  );
  if ($("videoMbps")) {
    const bitrate = $("videoMbps");
    bitrate.oninput = () => {
      bitrate.style.setProperty("--pct", ((Number(bitrate.value) - 2) * 100) / 78 + "%");
      bitrate.parentElement.querySelector("output").textContent = bitrate.value + " Mbps";
    };
    bitrate.onchange = () => {
      prefs.videoMbps = Number(bitrate.value);
      refresh();
    };
  }
  for (const [key, property] of [
    ["container", "outputFormat"],
    ["sound", "audioQuality"],
  ])
    all("#paneContent [data-" + key + "]").forEach(
      (el) =>
        (el.onclick = () => {
          prefs[property] = el.dataset[key];
          refresh();
        }),
    );
  for (const key of ["delay", "fps", "resolution"])
    all("[data-" + key + "]").forEach(
      (el) =>
        (el.onclick = () => {
          prefs[key] = Number(el.dataset[key]);
          refresh();
        }),
    );
  all("[data-defaultlayout]").forEach(
    (el) =>
      (el.onclick = () => {
        prefs.layout = el.dataset.defaultlayout;
        delete prefs.scene;
        delete prefs.cameraGrades;
        delete prefs.cameraCutoutEnabled;
        refresh();
      }),
  );
  bind({ id: "quality", run: () => showPane("Files & Quality") });
  bind({ id: "openFolder", run: folder });
  bind({ id: "reviewFolders", run: reviewLocations });
  bind({
    id: "chooseFolder",
    run: async () => {
      const result = await native({ cmd: "chooseFolder" });
      if (!result.folder) return;
      init.outputRoot = result.folder;
      activeFolder = filter = "";
      take = lastProject = null;
      thumbnails.clear();
      nav();
      refresh();
      const items = await checkInterruptedRecordings();
      if (items.length) await showRecovery(items);
    },
  });
  bind({
    id: "refreshDevices",
    run: async () => {
      init.devices = await native({ cmd: "devices" });
      refresh();
    },
  });
  bind({ id: "manageSharing", run: showShared });
  bind({ id: "configureAI", run: agentSetup });
  bind({ id: "launchReels", run: () => showReels({ manage: true }) });
  bind({
    id: "bindPortalShortcuts",
    run: async () => {
      const button = $("bindPortalShortcuts");
      button.disabled = true;
      try {
        const enable = !prefs.portalShortcuts;
        const result = await native({ cmd: "portalShortcuts", enable, arm: false });
        const keys = result.shortcuts || {};
        prefs.portalShortcuts = enable && !!(keys.stop || keys.controls);
        applyDesktopKeys(keys);
        if (!prefs.portalShortcuts) delete prefs.desktopKeys;
        storePrefs();
        refresh();
        if (enable && !prefs.portalShortcuts) notify("No desktop shortcuts were enabled.");
      } finally {
        button.disabled = false;
      }
    },
  });
  bind({ id: "hotkeys", run: shortcuts });
  bind({
    id: "silver",
    run: () => {
      Object.assign(prefs, { accent: "Graphite", finish: "Satin", tint: "Neutral" });
      refresh();
    },
  });
  bind({
    id: "resetPanes",
    run: () => {
      for (const key of [
        "inspectorWidth",
        "captureWidth",
        "timelineHeight",
        "compactTimelineHeight",
        "collapsedTracks",
        "sidebarHidden",
      ])
        delete prefs[key];
      nav();
      refresh();
    },
  });
  bind({ id: "saveProfile", run: () => saveRecordingProfile(refresh) });
  all("[data-remove]").forEach(
    (el) =>
      (el.onclick = () => {
        prefs.profiles = profile.filter((_, index) => index !== Number(el.dataset.remove));
        refresh();
      }),
  );
  all("[data-load]").forEach(
    (el) =>
      (el.onclick = () => {
        applyRecordingProfile(profile[Number(el.dataset.load)]).catch(failure);
      }),
  );
}
async function settings() {
  if (busy || recording) return;
  await leave();
  const ticket = opening;
  playback = null;
  setPage("settings");
  $("toolbar").innerHTML = "<h2>Settings</h2>";
  $("preferences").innerHTML = `<div class="column" id="prefNav">
    <label class="find row">${icon("search")}<input type="search" placeholder="Search settings" aria-label="Search settings" id="prefSearch"></label>
    ${panes
      .map(
        ([
          title,
          glyph,
        ]) => `${{ Appearance: "<h4>General</h4>", Recording: "<h4>Capture &amp; files</h4>", "iPhone Camera": "<h4>Connections</h4>" }[title] || ""}
       <button class="navrow" data-pane="${esc(title)}">${icon(glyph)}${esc(title)}</button>`,
      )
      .join("")}
    </div><div class="grow" id="paneContent"></div>`;
  all("[data-pane]").forEach(
    (el) =>
      (el.onclick = () => {
        $("paneContent").scrollTop = 0;
        showPane(el.dataset.pane);
      }),
  );
  $("prefSearch").oninput = ({ target }) => {
    const term = target.value.trim().toLowerCase();
    all("[data-pane]").forEach((el, i) => (el.hidden = !panes[i].join(" ").toLowerCase().includes(term)));
    all("#prefNav h4").forEach((title) => (title.hidden = !!term));
    const first = document.querySelector("[data-pane]:not([hidden])");
    if (first) showPane(first.dataset.pane);
    else $("paneContent").innerHTML = "<h2>No matching settings</h2>";
  };
  showPane(preferencesTab);
  const devices = await native({ cmd: "devices" });
  if (ticket !== opening) return;
  init.devices = devices;
  if (preferencesTab === "Permissions") showPane(preferencesTab);
}
