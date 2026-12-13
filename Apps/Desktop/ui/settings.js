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
  ["Accounts", "link", "Share videos and sign in"],
  ["Integrations", "terminal", "Connect AI clients and BlitzReels"],
];
let preferencesTab = "Recording";
function settingRow({ title, detail = "", body }) {
  return `<div class="line preferenceRow"><div class="column grow"><b>${esc(title)}</b>${detail ? `<small>${esc(detail)}</small>` : ""}</div>${body}</div>`;
}
function preferenceToggle({ id, title, detail, checked }) {
  return settingRow({
    title,
    detail,
    body: `<button class="switch ${checked ? "on" : ""}" role="switch" id="${id}" aria-checked="${checked}" aria-label="${esc(title)}"></button>`,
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
  const fps = prefs.fps || 30;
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
        ["Resolution", "Source"],
        ["Frame rate", fps + " fps"],
        ["Format", "MP4"],
        ["Aspect ratio", aspect.id.split(" ").at(-1)],
      ]
        .map(([label, value]) => `<div class="column"><small>${label}</small><strong>${value}</strong></div>`)
        .join("")}</div>
      <div class="row summary">${summary || "Choose inputs in Studio"}</div>`,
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
          detail: "Show the pointer when the screen source records it separately.",
          checked: prefs.includeCursor !== false,
        }),
        preferenceToggle({
          id: "hideToolbar",
          title: "Blur browser toolbar",
          detail: "Blur the top of the screen track in previews and exports.",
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
        settingRow({
          title: "Shortcuts",
          detail: init.canStopGlobally
            ? "Ctrl Shift R stops recording from any window."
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
      ) +
      heading("Capture") +
      group(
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
          title: "Source files",
          detail:
            "Keep screen, camera, microphone and system audio on separate tracks. Set output resolution and quality at export.",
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
      settingRow({
        title: "Whisper Base",
        detail: "Transcribe and time captions on this computer. Your audio stays on this device.",
        body: '<span class="quiet">Installed</span>',
      }),
      settingRow({
        title: "Audio source",
        detail: "Automatic uses the microphone when available, otherwise system audio.",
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
    );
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
        body: link({ id: "launchReels", glyph: "external", title: "Open BlitzReels" }),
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
  for (const id of ["speechLanguage", "speechSource", "recordingControls"]) {
    if ($(id))
      $(id).onchange = () => {
        prefs[id] = $(id).value;
        storePrefs();
      };
  }
  for (const id of ["preview", "hideToolbar", "includeCursor"])
    bind({
      id,
      run: () => {
        prefs[id] = $(id).getAttribute("aria-checked") !== "true";
        refresh();
      },
    });
  for (const key of ["delay", "fps"])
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
        refresh();
      }),
  );
  bind({ id: "quality", run: () => showPane("Files & Quality") });
  bind({ id: "openFolder", run: folder });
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
  bind({ id: "launchReels", run: () => native({ cmd: "openBlitzReels" }) });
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
  bind({
    id: "saveProfile",
    run: () => {
      modal(`<form id="newProfile"><div class="stack"><h2>Save recording profile</h2><label class="column">Name<input required id="profileName" maxlength="64" autocomplete="off"></label></div>
      <div class="actions"><button type="button" data-close>Cancel</button><button type="submit" class="accent">Save</button></div></form>`);
      $("profileName").focus();
      $("newProfile").onsubmit = (event) => {
        event.preventDefault();
        const title = $("profileName").value.trim();
        if (!title) return;
        const snapshot = {};
        for (const key of [
          "devices",
          "extraDevices",
          "preview",
          "minimize",
          "recordingControls",
          "delay",
          "includeCursor",
          "hideToolbar",
          "scene",
          "backdrop",
          "microphoneVolume",
          "systemAudioVolume",
          "lastDevices",
        ])
          if (key in prefs) snapshot[key] = copy(prefs[key]);
        prefs.profiles = [
          ...profile,
          { title, fps, layout: aspect.id, snapshot, root: init.outputRoot, folder: activeFolder },
        ];
        $("sheet").close();
        refresh();
      };
    },
  });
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
        const item = profile[Number(el.dataset.load)];
        for (const key of [
          "devices",
          "extraDevices",
          "preview",
          "minimize",
          "recordingControls",
          "delay",
          "includeCursor",
          "hideToolbar",
          "scene",
          "backdrop",
          "microphoneVolume",
          "systemAudioVolume",
          "lastDevices",
        ])
          delete prefs[key];
        Object.assign(prefs, copy(item.snapshot), { fps: item.fps, layout: item.layout });
        if (item.root === init.outputRoot) activeFolder = item.folder || "";
        refresh();
        newRecording().catch(failure);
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
        (
          [title, glyph],
          index,
        ) => `${{ 0: "<h4>General</h4>", 3: "<h4>Capture &amp; files</h4>", 6: "<h4>Connections</h4>" }[index] || ""}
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
