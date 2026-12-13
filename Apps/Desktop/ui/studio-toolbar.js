"use strict";

const profileFields = [
  "devices",
  "extraDevices",
  "cameraAngles",
  "cameraGrades",
  "cameraCutoutEnabled",
  "resolution",
  "videoMbps",
  "audioQuality",
  "outputFormat",
  "includesRecorderUI",
  "preview",
  "minimize",
  "recordingControls",
  "delay",
  "includeCursor",
  "hideToolbar",
  "scene",
  "backdrop",
  "backgroundAnimated",
  "microphoneVolume",
  "systemAudioVolume",
  "lastDevices",
  "combined",
  "guides",
  "safeZones",
];

function saveRecordingProfile(refresh) {
  modal(`<form id="newProfile"><div class="stack"><h2>Save recording profile</h2><label class="column">Name<input required id="profileName" maxlength="64" autocomplete="off"></label></div>
    <div class="actions"><button type="button" data-close>Cancel</button><button type="submit" class="accent">Save</button></div></form>`);
  $("profileName").focus();
  $("newProfile").onsubmit = (event) => {
    event.preventDefault();
    const title = $("profileName").value.trim();
    if (!title) return;
    const snapshot = {};
    for (const key of profileFields) if (key in prefs) snapshot[key] = copy(prefs[key]);
    if (page() === "capture") {
      snapshot.devices = Object.fromEntries(Object.keys(init.devices).map((key) => [key, capture[key]]));
      snapshot.scene = copy(edit.scene);
      snapshot.cameraAngles = angles();
    }
    const layout = prefs.layout || layouts[0].id;
    (prefs.profiles ||= []).push({
      title,
      fps: recordingQuality().fps,
      layout,
      snapshot,
      root: init.outputRoot,
      folder: activeFolder,
    });
    storePrefs();
    $("sheet").close();
    refresh();
  };
}

async function applyRecordingProfile(item) {
  if (busy || recording) return;
  for (const key of profileFields) delete prefs[key];
  Object.assign(prefs, copy(item.snapshot), { fps: item.fps, layout: item.layout });
  if (item.root === init.outputRoot) activeFolder = item.folder || "";
  storePrefs();
  await newRecording({ reload: page() === "capture" });
}

function toolbarAction({ id, title, glyph, state, tone }) {
  const name = title + (state ? ", " + state : "");
  return `<button type="button" aria-haspopup="dialog" class="studioAction quiet ${tone}" id="${id}"
    title="${esc(name)}" aria-label="${esc(name)}">${icon(glyph)}<span>${esc(title)}${state ? `<small>${esc(state)}</small>` : ""}</span></button>`;
}

function toolbarMenu({ id, title, options }) {
  const anchor = $(id);
  const dialog = document.createElement("dialog");
  dialog.className = "studioMenu";
  dialog.setAttribute("aria-label", title);
  dialog.innerHTML = `<h4>${esc(title)}</h4><div class="column">${options
    .map(
      ({ name, detail, glyph, selected, action }) =>
        `<button type="button" data-action="${action}" class="quiet" ${selected === undefined ? "" : `aria-pressed="${selected}"`}>
      ${icon(glyph)}<span class="column grow"><b>${esc(name)}</b>${detail ? `<small>${esc(detail)}</small>` : ""}</span>
      ${selected ? icon("check") : ""}</button>`,
    )
    .join("")}</div>`;
  document.body.append(dialog);
  const bounds = anchor.getBoundingClientRect();
  const close = () => dialog.close();
  dialog.addEventListener(
    "close",
    () => {
      anchor.setAttribute("aria-expanded", "false");
      window.removeEventListener("resize", close);
      dialog.remove();
    },
    { once: true },
  );
  window.addEventListener("resize", close);
  anchor.setAttribute("aria-expanded", "true");
  dialog.showModal();
  dialog.style.left =
    clamp({
      value: bounds.left + (bounds.width - dialog.offsetWidth) / 2,
      min: 8,
      max: innerWidth - dialog.offsetWidth - 8,
    }) + "px";
  dialog.style.top = bounds.bottom + 5 + "px";
  dialog.onpointerdown = (event) => {
    const box = dialog.getBoundingClientRect();
    if (
      event.clientX < box.left ||
      event.clientX > box.right ||
      event.clientY < box.top ||
      event.clientY > box.bottom
    )
      close();
  };
  dialog.querySelectorAll("button").forEach((el, index) => {
    el.onclick = async () => {
      close();
      try {
        await options[index].run();
      } catch (error) {
        failure(error);
      }
    };
  });
}

function verticalCanvas() {
  return layoutName() === layouts[0].id;
}

function renderGuides() {
  const grid = prefs.guides === true;
  const safe = prefs.safeZones === true && verticalCanvas();
  const view = $("guides");
  view.hidden = page() !== "capture" || !(grid || safe);
  view.classList.toggle("thirds", grid);
  view.innerHTML = safe
    ? `<div class="safeInset"></div><small>Captions and app buttons cover this area</small>`
    : "";
}

function studioActions() {
  const grid = prefs.guides === true;
  const safe = prefs.safeZones === true && verticalCanvas();
  const visible = prefs.includesRecorderUI === true;
  const state = grid && safe ? "Framing, safe zones" : grid ? "Framing" : safe ? "Safe zones" : "Off";
  return `<div class="row studioActions">
    ${toolbarAction({ id: "recordingProfiles", glyph: "profiles", title: "Profiles", state: "", tone: "" })}
    ${toolbarAction({ id: "showGuides", glyph: "guides", title: "Guides", state, tone: grid || safe ? "enabled" : "" })}
    ${init.floatingControls ? toolbarAction({ id: "recordVisibility", glyph: visible ? "eye" : "privacy", title: "App", state: visible ? "Visible" : "Hidden", tone: visible ? "warning" : "" }) : ""}
    ${tool({ id: "layers", glyph: "panel", label: "Show or hide inspector", active: captureInspector })}
  </div>`;
}

function bindStudioActions() {
  const toggleGuide = (key) => {
    prefs[key] = !prefs[key];
    storePrefs();
    captureChrome();
    $(key === "includesRecorderUI" ? "recordVisibility" : "showGuides").focus();
  };
  click({
    id: "showGuides",
    run: () =>
      toolbarMenu({
        id: "showGuides",
        title: "Guides · never recorded",
        options: [
          {
            action: "grid",
            name: "Framing guide",
            detail: "Eyes on the top line of the 3×3 grid",
            glyph: "guides",
            selected: !!prefs.guides,
            run: () => toggleGuide("guides"),
          },
          ...(verticalCanvas()
            ? [
                {
                  action: "safe",
                  name: "App safe zones",
                  detail: "Where TikTok, Reels and Shorts put buttons",
                  glyph: "vertical",
                  selected: !!prefs.safeZones,
                  run: () => toggleGuide("safeZones"),
                },
              ]
            : []),
        ],
      }),
  });
  if ($("recordVisibility"))
    click({
      id: "recordVisibility",
      run: () =>
        toolbarMenu({
          id: "recordVisibility",
          title: "BlitzRecorder in the video",
          options: [false, true].map((show) => ({
            action: show ? "show" : "hide",
            name: show ? "Show BlitzRecorder" : "Hide BlitzRecorder",
            detail: show
              ? "Include the recorder in a tutorial"
              : "Keep its windows and controls out of this recording",
            glyph: show ? "eye" : "privacy",
            selected: show === !!prefs.includesRecorderUI,
            run: () => {
              if (show !== !!prefs.includesRecorderUI) toggleGuide("includesRecorderUI");
            },
          })),
        }),
    });
  click({
    id: "recordingProfiles",
    run: () =>
      toolbarMenu({
        id: "recordingProfiles",
        title: "Recording profiles",
        options: [
          ...(prefs.profiles || []).map((item, index) => ({
            action: "profile" + index,
            glyph: "profiles",
            name: item.title,
            detail: item.layout + " · " + item.fps + " fps",
            run: () => applyRecordingProfile(item),
          })),
          {
            action: "create",
            name: "Save profile…",
            glyph: "plus",
            run: () => saveRecordingProfile(() => notify("Profile saved")),
          },
          { action: "folder", name: "Show recordings folder", glyph: "folder", run: folder },
          {
            action: "preferences",
            name: "Recording settings",
            glyph: "settings",
            run: () => {
              preferencesTab = "Recording";
              return settings();
            },
          },
        ],
      }),
  });
  renderGuides();
}
