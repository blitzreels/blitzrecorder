"use strict";

const pacing = [
  { id: "gentle", label: "Gentle", minimum: 0.5, space: 0.3 },
  { id: "balanced", label: "Balanced", minimum: 0.3, space: 0.15 },
  { id: "strong", label: "Strong", minimum: 0.15, space: 0.05 },
];
const mistakeNames = { retake: "Retakes", sound: "Sounds", filler: "Filler words" };
const pauseCut = (cut) => cut.kind === "silence" && cut.source === "auto";
let cleanup, audition;
const cleanupVisible = () => page() === "editor" && tab === "cleanup";
const currentCleanup = () => cleanupVisible() && cleanup?.token === opening;
function resetCleanup() {
  audition = null;
  cleanup = null;
}
function cleanupSettings(id) {
  const index = Math.max(
    0,
    pacing.findIndex((value) => value.id === id),
  );
  const strength = pacing[index];
  return {
    intensity: index + 1,
    minimumDuration: strength.minimum,
    paddingBefore: strength.space,
    paddingAfter: strength.space,
    minimumAudio: [0.1, 0.2, 0.3][index],
    automaticThreshold: true,
    threshold: -42,
    customized: false,
    linkedPadding: true,
  };
}
function startCleanup() {
  if (cleanup?.token === opening && cleanup.transcript === transcript) return;
  const settings = { ...cleanupSettings("gentle"), ...prefs.silence };
  cleanup = {
    token: opening,
    transcript,
    settings,
    fine: false,
    mode: "silence",
    include: new Set(Object.keys(mistakeNames)),
    pauses: [],
    ignored: new Set(),
    status: playback.hasAudio ? "pending" : "empty",
    scan: 0,
  };
}
function cleanupCandidates() {
  if (!currentCleanup()) return [];
  const covered = (range) =>
    edit.cuts.some(
      (c) => c.isEnabled !== false && c.start <= range.start + 0.01 && c.end >= range.end - 0.01,
    );
  if (cleanup.mode === "mistakes")
    return mistakes.filter((item) => item.end > item.start + 0.02 && item.start < duration && !covered(item));
  return cleanup.pauses.filter((item) => !covered(item));
}
function selectedCuts() {
  return cleanupCandidates().filter((item) =>
    cleanup.mode === "silence" ? !cleanup.ignored.has(item.id) : cleanup.include.has(item.kind),
  );
}
function cleanupMarkers(fraction) {
  if (!currentCleanup()) return "";
  return selectedCuts()
    .map(
      (item) =>
        `<i class="suggestion" style="left:${fraction(item.start)};width:${fraction(item.end - item.start)}"></i>`,
    )
    .join("");
}
function refreshCleanup() {
  if (currentCleanup()) {
    inspector();
    timeline();
  }
}
function keepPauseAt(seconds) {
  if (!currentCleanup() || cleanup.mode !== "silence") return false;
  const match = cleanupCandidates().find((c) => c.start <= seconds && c.end >= seconds);
  if (!match) return false;
  togglePauseSelection(match);
  return true;
}
function togglePauseSelection(pause) {
  endAudition().catch(failure);
  if (cleanup.ignored.has(pause.id)) cleanup.ignored.delete(pause.id);
  else cleanup.ignored.add(pause.id);
  refreshCleanup();
}
async function scanPauses() {
  const state = cleanup;
  const scan = ++state.scan;
  state.status = "loading";
  state.pauses = [];
  state.ignored.clear();
  try {
    await saved;
    if (state !== cleanup) return;
    state.levels ||= native({ cmd: "audioLevels", ...project() });
    const { rmsDb } = await state.levels;
    if (state !== cleanup || scan !== state.scan) return;
    const result = await engine({
      command: "previewSilence",
      ...project(),
      rmsDb,
      duration,
      settings: state.settings,
    });
    if (state !== cleanup || scan !== state.scan) return;
    state.pauses = result.pauses;
    state.status = "ready";
  } catch (error) {
    if (state !== cleanup || scan !== state.scan) return;
    state.levels = null;
    state.status = "error";
    state.error = error.message;
  }
  refreshCleanup();
}
function silencePanel() {
  const { status, settings, ignored } = cleanup;
  if (status === "empty")
    return sections(`<div class="cleanupEmpty">
      <small class="row">${icon("warning")}No audio to scan</small>
      <h2>Nothing to scan</h2><p>No readable audio was found. Select a take with a microphone or audio track.</p>
    </div>`);
  if (status === "error")
    return sections(
      `<h3>Scan interrupted</h3><p>${esc(cleanup.error)}</p><button id="retryScan">Try again</button>`,
    );
  if (status !== "ready") return sections("<h3>Scanning audio…</h3><progress></progress>");
  const suggestions = cleanupCandidates();
  const selected = selectedCuts();
  const applied = edit.cuts.filter(pauseCut);
  const label = selected.length === 1 ? "1 pause" : selected.length + " pauses";
  const seconds = selected.reduce((sum, c) => sum + c.end - c.start, 0);
  return sections(
    `<div class="line"><h3>${suggestions.length ? label + " selected" : applied.length ? "Pauses cut" : "No pauses found"}</h3>
    <small>${seconds > 0 ? precise(seconds) : ""}</small></div>
    <p>${suggestions.length ? "Right-click a pause on the timeline to keep it." : applied.length ? "Your original audio is still available." : "Try a stronger setting or adjust the quiet level."}</p>`,
    `<h3>Strength</h3>${segment({ key: "strength", values: pacing, value: pacing[settings.intensity - 1]?.id })}
    <details id="fineTune" ${cleanup.fine ? "open" : ""}><summary>Fine-tune</summary><div class="stack">
    ${toggle({ id: "autoLevel", label: "Automatic quiet level", on: settings.automaticThreshold })}
    ${settings.automaticThreshold ? "" : slider({ id: "threshold", label: "Quiet level", min: -70, max: -5, value: settings.threshold, unit: " dB" })}
    ${slider({ id: "minimumDuration", label: "Shortest pause", min: 0.05, max: 3, step: 0.05, value: settings.minimumDuration, unit: " s" })}
    ${slider({ id: "paddingBefore", label: "Space around words", min: 0, max: 1, step: 0.05, value: settings.paddingBefore, unit: " s" })}
    </div></details>`,
    `<button id="listenCuts" ${!selected.length ? "disabled" : ""}>${icon(audition ? "pause" : "play")}${audition ? "Stop preview" : "Play with pauses cut"}</button>
    <button class="accent" id="applySilence" ${!selected.length ? "disabled" : ""}>Cut ${label}</button>
    ${applied.length ? '<button id="restoreSilence" class="quiet">Restore pauses</button>' : ""}`,
    suggestions.length
      ? `<details id="pauseList" ${cleanup.expanded ? "open" : ""}><summary>Review pauses · ${suggestions.length}</summary>${suggestions
          .map(
            (item, index) => `<div class="line">
    <button class="quiet" data-locate="${index}">${icon("play")}${precise(item.start)} – ${precise(item.end)}</button>
    <button data-keep="${index}" aria-pressed="${ignored.has(item.id)}">${ignored.has(item.id) ? "Include" : "Keep"}</button></div>`,
          )
          .join("")}</details>`
      : "",
  );
}
function mistakePanel() {
  if (!transcript)
    return sections(`<h3>Find mistakes</h3><p>Generate a transcript to find retakes, sounds and filler words.</p>
    <button id="transcribe" ${playback.hasAudio && !speechJob ? "" : "disabled"}>${speechJob === take.directory ? "Transcribing…" : "Generate transcript"}</button>`);
  const candidates = cleanupCandidates();
  if (!candidates.length)
    return sections("<h3>No mistakes found</h3><p>No more retakes, sounds or filler words to review.</p>");
  const selected = selectedCuts();
  return sections(
    `<h3>Include</h3>${Object.entries(mistakeNames)
      .map(([id, name]) => {
        const count = candidates.filter((item) => item.kind === id).length;
        return count
          ? toggle({ id: "include" + id, label: name + " · " + count, on: cleanup.include.has(id) })
          : "";
      })
      .join("")}
    <button id="listenCuts" ${selected.length ? "" : "disabled"}>${icon(audition ? "pause" : "play")}${audition ? "Stop preview" : "Play with mistakes cut"}</button>
    <button class="accent" id="cutMistakes" ${selected.length ? "" : "disabled"}>Cut ${selected.length} ${selected.length === 1 ? "mistake" : "mistakes"}</button>`,
    ...candidates.map(
      (
        item,
        index,
      ) => `<div class="line"><button class="quiet" data-locate="${index}">${icon("play")}${precise(item.start)} · ${mistakeNames[item.kind]}</button>
    <button data-cutmistake="${index}">Cut</button></div><p>${esc(item.text)}</p>`,
    ),
  );
}
function cleanupPanel() {
  startCleanup();
  return (
    `<div class="row cleanupTabs">${segment({
      key: "cleanup",
      values: [
        { id: "silence", label: "Silence", icon: "cleanup" },
        { id: "mistakes", label: "Mistakes", icon: "text" },
      ],
      value: cleanup.mode,
    })}${tool({ id: "cleanupHelp", glyph: "info", label: "About Cleanup" })}</div>` +
    (cleanup.mode === "silence" ? silencePanel() : mistakePanel()) +
    (edit.cuts.length
      ? sections(
          `<h3>Removed ranges</h3>${edit.cuts.map((cut, i) => `<div class="line"><span>${precise(cut.start)} – ${precise(cut.end)}</span><button data-restore="${i}">Restore</button></div>`).join("")}`,
        )
      : "")
  );
}
async function endAudition() {
  if (!audition) return;
  const current = audition;
  audition = null;
  if (current.token === opening) {
    await current.ready.catch(() => {});
    if (current.token === opening) await native({ cmd: "reloadKeptRanges", ...project() });
  }
}
async function applyCleanup({ items, preview }) {
  if (audition) {
    if (playing) await togglePlay();
    await endAudition();
    if (preview) return refreshCleanup();
  }
  if (!items.length || !currentCleanup()) return;
  const token = opening;
  const before = JSON.stringify(edit.cuts);
  const cuts = [
    ...edit.cuts,
    ...items.map((item) =>
      item.kind === "silence"
        ? item
        : {
            id: crypto.randomUUID(),
            start: Math.max(0, item.start),
            end: Math.min(duration, item.end),
            kind: "manual",
            source: "auto",
            isEnabled: true,
          },
    ),
  ].sort((a, b) => a.start - b.start);
  await saved;
  const proposed = await engine({ command: "computeTimeMap", duration, cuts });
  if (!currentCleanup() || token !== opening || before !== JSON.stringify(edit.cuts)) return;
  if (proposed.editedDuration < 0.1) throw Error("Keep at least 0.1 seconds of your recording.");
  if (playing) await togglePlay();
  if (!preview) {
    change(() => {
      edit.cuts = cuts;
    });
    inspector();
    return saved;
  }
  const session = { token, ready: native({ cmd: "previewCuts", ...project(), cuts }) };
  audition = session;
  try {
    await session.ready;
    if (audition !== session) return;
    await seek(Math.max(0, items.reduce((min, item) => Math.min(min, item.start), duration) - 1));
    if (audition === session) await togglePlay();
  } catch (error) {
    await endAudition();
    throw error;
  } finally {
    refreshCleanup();
  }
}
function bindCleanup() {
  click({
    id: "cleanupHelp",
    run: () =>
      modal(`<div class="stack"><h2>Cleanup</h2>
  <p>Silence finds pauses in your microphone track, or system audio when there’s no microphone. Transcribed words stay protected.</p>
  <p>Mistakes finds retakes and filler words in the transcript. You can listen before applying a cut and restore it from Removed ranges.</p></div>
  <div class="actions"><button data-close>Done</button></div>`),
  });
  if (cleanup.status === "pending") scanPauses();
  const updateSettings = (next) => {
    endAudition().catch(failure);
    prefs.silence = cleanup.settings = next;
    storePrefs();
    scanPauses();
    refreshCleanup();
  };
  all("[data-cleanup]").forEach(
    (button) =>
      (button.onclick = () => {
        endAudition().catch(failure);
        cleanup.mode = button.dataset.cleanup;
        refreshCleanup();
      }),
  );
  all("[data-strength]").forEach(
    (button) => (button.onclick = () => updateSettings(cleanupSettings(button.dataset.strength))),
  );
  if ($("fineTune"))
    $("fineTune").ontoggle = (event) => {
      if (event.target.isConnected) cleanup.fine = event.target.open;
    };
  if ($("pauseList"))
    $("pauseList").ontoggle = (event) => {
      if (event.target.isConnected) cleanup.expanded = event.target.open;
    };
  if ($("retryScan"))
    click({
      id: "retryScan",
      run: () => {
        scanPauses();
        refreshCleanup();
      },
    });
  if ($("autoLevel"))
    click({
      id: "autoLevel",
      run: () =>
        updateSettings({
          ...cleanup.settings,
          automaticThreshold: !cleanup.settings.automaticThreshold,
          customized: true,
        }),
    });
  for (const key of ["threshold", "minimumDuration", "paddingBefore"])
    if ($(key))
      $(key).onchange = (event) => {
        const settings = { ...cleanup.settings, [key]: Number(event.target.value), customized: true };
        settings.paddingAfter = settings.paddingBefore;
        updateSettings(settings);
      };
  if ($("listenCuts"))
    click({ id: "listenCuts", run: () => applyCleanup({ items: selectedCuts(), preview: true }) });
  for (const id of ["cutMistakes", "applySilence"])
    if ($(id)) click({ id, run: () => applyCleanup({ items: selectedCuts(), preview: false }) });
  if ($("restoreSilence"))
    click({
      id: "restoreSilence",
      run: () => {
        change(() => {
          edit.cuts = edit.cuts.filter((item) => !pauseCut(item));
        });
        inspector();
      },
    });
  if ($("transcribe"))
    click({
      id: "transcribe",
      run: async () => {
        await transcribe();
        if (currentCleanup() && transcript) {
          startCleanup();
          cleanup.mode = "mistakes";
          refreshCleanup();
        }
      },
    });
  for (const id of Object.keys(mistakeNames))
    if ($("include" + id))
      click({
        id: "include" + id,
        run: () => {
          endAudition().catch(failure);
          if (cleanup.include.has(id)) cleanup.include.delete(id);
          else cleanup.include.add(id);
          refreshCleanup();
        },
      });
  const candidates = cleanupCandidates();
  all("[data-locate]").forEach(
    (button) =>
      (button.onclick = async () => {
        try {
          if (playing) await togglePlay();
          await endAudition();
          await seek(Math.max(0, candidates[Number(button.dataset.locate)].start - 0.25));
          await togglePlay();
          refreshCleanup();
        } catch (error) {
          failure(error);
        }
      }),
  );
  all("[data-keep]").forEach(
    (button) => (button.onclick = () => togglePauseSelection(candidates[Number(button.dataset.keep)])),
  );
  all("[data-cutmistake]").forEach(
    (button) =>
      (button.onclick = () =>
        applyCleanup({ items: [candidates[Number(button.dataset.cutmistake)]], preview: false }).catch(
          failure,
        )),
  );
}
