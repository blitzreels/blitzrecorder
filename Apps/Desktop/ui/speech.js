"use strict";

let speechJob = "";
const queuedSpeech = [];
const hasAutomaticSpeech = () => prefs.automaticSpeech !== false;
const speakerDisplay = (speaker) => speaker?.name?.trim() || speaker?.id || "Unassigned speaker";

function speechSourceSettings() {
  return {
    language: prefs.speechLanguage || "auto",
    audioSource: prefs.speechSource || "auto",
    speakerCount: prefs.speakerCount || "automatic",
    vocabulary: prefs.speechVocabulary || "",
    model: prefs.speechModel || "base",
    speakerNames: (transcript?.speakers || [])
      .map((speaker) => speaker.name)
      .filter((name) => name && name !== "You"),
  };
}

function speechTarget(automatic) {
  return {
    directory: take.directory,
    originalTitle: take.title,
    token: opening,
    duration,
    automatic,
    ...speechSourceSettings(),
  };
}

function refreshTranscript() {
  if (!take || !edit || !playback) return;
  if (page() === "editor") {
    if (tab === "text" || tab === "cleanup") inspector();
    timeline();
  } else if (page() === "library") libraryDetail();
}

function enqueueAutomaticSpeech() {
  if (!hasAutomaticSpeech() || !take || !playback || (!take.microphonePath && !take.systemAudioPath)) return;
  const job = speechTarget(true);
  if (!queuedSpeech.some(({ directory }) => directory === job.directory)) queuedSpeech.push(job);
  nextSpeech();
}

function nextSpeech() {
  if (speechJob || !queuedSpeech.length) return;
  const job = queuedSpeech.shift();
  recognizeSpeech(job).catch((error) => notify("Transcript unavailable. " + error.message));
}

async function transcribe() {
  if (speechJob || !take || !playback) return;
  return recognizeSpeech(speechTarget(false));
}

async function applySpeechTitle({ job, suggestion }) {
  if (!suggestion || !job.automatic) return;
  const parts = components(job.originalTitle);
  parts[parts.length - 1] = suggestion;
  const title = parts.join(divider);
  const rename = await engine({
    command: "renameRecording",
    directory: job.directory,
    title,
    previousTitle: job.originalTitle,
  });
  if (!rename.saved) return;
  for (const item of [lastProject, take, ...library]) {
    if (item && pathKey(item.directory) === pathKey(job.directory)) item.title = title;
  }
  if (take && pathKey(take.directory) === pathKey(job.directory)) {
    const label = document.querySelector("#toolbar .title");
    if (label) {
      label.title = title;
      label.querySelector("span").textContent = title;
    }
  }
  if (page() === "library") listClips();
}

async function recognizeSpeech(job) {
  const { directory, token, automatic } = job;
  const current = () =>
    take &&
    playback &&
    edit &&
    pathKey(take.directory) === pathKey(directory) &&
    ["editor", "library"].includes(page());
  speechJob = directory;
  if (current()) {
    for (const button of [$("transcribe"), $("generate"), $("captionFromSpeech")]) {
      if (!button) continue;
      button.disabled = true;
      button.textContent = "Transcribing…";
    }
  }
  try {
    await saved;
    if (!automatic && (token !== opening || !current())) return;
    const plan = await engine({
      command: "desktopSpeechPlan",
      vocabulary: job.vocabulary,
      model: job.model,
      speakerNames: job.speakerNames,
    });
    const result = await native({
      cmd: "transcribeTake",
      directory,
      automatic,
      duration: job.duration,
      language: job.language,
      speakerCount: job.speakerCount,
      audioSource: job.audioSource,
      prompt: plan.prompt,
      modelPath: plan.modelPath || "",
    });
    if (automatic)
      await applySpeechTitle({ job, suggestion: result.transcript.suggestedTitle }).catch(failure);
    if (!current()) {
      if (!recording) notify("Transcript saved");
      return;
    }
    transcript = result.transcript;
    clearVoiceReview();
    mistakes = result.mistakes;
    if (!automatic && !edit.captions.cues.length && token === opening) {
      change(() => (edit.captions.cues = result.cues));
      await saved;
    }
    notify("Transcript ready");
  } finally {
    speechJob = "";
    if ($("speechModelList")) showSpeechModels();
    refreshTranscript();
    nextSpeech();
  }
}

function speakerHeading({ word, index, words, speakers }) {
  const previous = words[index - 1];
  if (previous && previous.speakerID === word.speakerID && word.startTime - previous.endTime < 4) return "";
  const speaker = speakers.get(word.speakerID);
  const proposed = speaker?.identitySuggestion?.name;
  const label = esc(proposed ? `${speakerDisplay(speaker)} · ${proposed}?` : speakerDisplay(speaker));
  if (!speaker) return "";
  return `<div class="speakerTurn"><button type="button" class="quiet" title="Edit speaker" data-speaker="${esc(speaker.id)}">
    <i></i><strong class="ellipsis">${label}</strong>${icon("tune")}</button>
    <button class="quiet" data-jump-speech="${index}" title="Go to this time">${timecode(word.startTime)}</button></div>`;
}

function editSpeaker(speaker) {
  const others = transcript.speakers.filter((item) => item.id !== speaker.id);
  const directory = take.directory;
  const transcriptID = transcript.id;
  const previous = opening;
  modal(`<form id="speakerEdit"><div class="stack"><h2>Edit speaker</h2>
      <label class="column">Name<input autocomplete="off" maxlength="80" id="speakerName"
      value="${esc(speaker.name)}" placeholder="${esc(speaker.id)}"></label>
      <small>${esc(speaker.context || speaker.id)} · Changes apply to this recording.</small>
      ${speaker.identitySuggestion ? `<button type="button" id="acceptSpeaker" title="${esc(speaker.identitySuggestion.evidence)}">Use “${esc(speaker.identitySuggestion.name)}”</button>` : ""}
      ${speaker.voice?.duration >= 3 && speaker.voice.embedding?.length === 256 ? rememberSpeakerPrompt() : ""}
      ${
        others.length
          ? `<label class="column">Merge into${picker({
              id: "mergeInto",
              label: "Merge into",
              value: "",
              values: [
                { id: "", label: "Keep separate" },
                ...others.map((other) => ({ id: other.id, label: speakerDisplay(other) })),
              ],
            })}</label><small hidden id="mergeWarning">Move all of this speaker’s words to the selected person. This cannot be undone.</small>`
          : ""
      }
    </div><div class="actions"><button type="button" data-close>Cancel</button>
    <button class="accent" type="submit" id="saveSpeaker">Save</button></div></form>`);
  if ($("acceptSpeaker"))
    $("acceptSpeaker").onclick = () => {
      $("speakerName").value = speaker.identitySuggestion.name;
      $("speakerName").focus();
    };
  if ($("rememberVoice")) bindRememberVoice();
  if ($("mergeInto"))
    $("mergeInto").onchange = () => {
      const merging = !!$("mergeInto").value;
      $("saveSpeaker").textContent = merging ? "Merge speakers" : "Save";
      $("mergeWarning").hidden = !merging;
      $("speakerName").disabled = merging;
      if ($("rememberVoiceRow")) $("rememberVoiceRow").hidden = merging;
      if ($("acceptSpeaker")) $("acceptSpeaker").hidden = merging;
    };
  $("speakerEdit").onsubmit = async (event) => {
    event.preventDefault();
    if (previous !== opening || transcript?.id !== transcriptID || speechJob) {
      return failure(Error("Wait for transcription to finish and reopen the speaker."));
    }
    $("saveSpeaker").disabled = true;
    const mergeInto = $("mergeInto")?.value;
    try {
      const updated = await engine({
        command: "editTranscriptSpeaker",
        directory,
        transcriptID,
        speakerID: speaker.id,
        ...(mergeInto
          ? { mergeInto }
          : {
              name: $("speakerName").value.trim(),
              remember: $("rememberVoice")?.getAttribute("aria-checked") === "true",
            }),
      });
      if (previous !== opening) return;
      transcript = updated.transcript;
      mistakes = updated.mistakes;
      clearVoiceReview();
      $("sheet").close();
      refreshTranscript();
    } catch (error) {
      failure(error);
    }
  };
  $("speakerName").select();
}

function showTranscript(target) {
  const words = transcript?.words || [];
  const speakers = new Map((transcript?.speakers || []).map((speaker) => [speaker.id, speaker]));
  target.innerHTML = `<div class="words">${
    words.length
      ? words
          .map(
            (word, index) =>
              speakerHeading({ word, index, words, speakers }) +
              `<button data-word="${index}" class="${edit.cuts.some((c) => c.isEnabled !== false && word.startTime >= c.start && word.startTime < c.end) ? "cut" : ""}">${esc(word.text)}</button>`,
          )
          .join(" ")
      : esc(transcript?.text || "No transcript yet.")
  }</div>
  <div class="row"><button id="transcribe" ${!speechJob && (take.microphonePath || take.systemAudioPath) ? "" : "disabled"}>${speechJob === take.directory ? "Transcribing…" : (transcript ? "Regenerate" : "Generate") + " transcript"}</button></div>`;
  const container = target.querySelector(".words");
  container.onclick = (event) => {
    const editButton = event.target.closest("[data-speaker]");
    if (editButton) return editSpeaker(speakers.get(editButton.dataset.speaker));
    const jump = event.target.closest("[data-jump-speech]");
    if (jump) return seek(words[Number(jump.dataset.jumpSpeech)].startTime).catch(failure);
    const button = event.target.closest("[data-word]");
    if (!button) return;
    const index = Number(button.dataset.word);
    const item = speechStrip?.items.find((entry) => entry.kind === "word" && entry.index === index);
    if (page() === "editor" && item && railTime.output(item.start) < railTime.output(item.end))
      selectSpoken({ event, target: item });
    else seek(words[index].startTime).catch(failure);
  };
  if (page() === "editor") refreshSpokenSelection();
  updateSpokenWord();
  click({ id: "transcribe", run: transcribe });
}
