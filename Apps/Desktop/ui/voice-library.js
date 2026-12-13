"use strict";

let speakerPlayback;
let voiceReview = null;

function clearVoiceReview() {
  voiceReview = null;
}

function rememberSpeakerPrompt() {
  const title = "Remember this voice on this computer";
  return `<div class="line" id="rememberVoiceRow"><div class="column grow"><b>${title}</b>
  <small>Save a voice profile and up to 12 seconds of audio locally to suggest this name in future recordings.</small></div>
  ${switchButton({ id: "rememberVoice", title, checked: false })}</div>`;
}

function bindRememberVoice() {
  const toggle = $("rememberVoice");
  toggle.type = "button";
  toggle.onclick = () => {
    toggle.setAttribute("aria-checked", String(toggle.classList.toggle("on")));
  };
}

function stopSpeakerSample() {
  const player = speakerPlayback;
  speakerPlayback = null;
  if (!player) return;
  player.audio.close().catch(() => {});
  player.button.innerHTML = icon("play");
  player.button.setAttribute("aria-pressed", "false");
}

function voiceBuffer({ audio, base64 }) {
  const bytes = Uint8Array.from(atob(base64), (char) => char.charCodeAt(0));
  const view = new DataView(bytes.buffer);
  for (let cursor = 12; cursor + 8 < view.byteLength;) {
    const id = view.getUint32(cursor);
    const size = view.getUint32(cursor + 4, true);
    cursor += 8;
    if (id === 0x64617461) {
      const frames = Math.floor(Math.min(size, view.byteLength - cursor) / 2);
      const buffer = audio.createBuffer(1, frames, 16000);
      const samples = buffer.getChannelData(0);
      for (let i = 0; i < frames; ++i) samples[i] = view.getInt16(cursor + i * 2, true) / 32768;
      return buffer;
    }
    cursor += size + (size & 1);
  }
  throw Error("The audio sample could not be played.");
}

function voiceRecording(voice) {
  return { directory: voice.directory, transcriptID: voice.transcriptID, speakerID: voice.speakerID };
}

async function playSpeakerSample({ button, voice }) {
  const current = speakerPlayback?.button === button;
  stopSpeakerSample();
  if (current) return;
  const audio = new AudioContext();
  speakerPlayback = { audio, button };
  button.innerHTML = icon("pause");
  button.setAttribute("aria-pressed", "true");
  try {
    await audio.resume();
    const result = await engine({
      command: "voiceLibrary",
      ...(voice.id
        ? { action: "preview", id: voice.id }
        : { action: "previewRecording", ...voiceRecording(voice) }),
    });
    if (speakerPlayback?.audio !== audio) return;
    const source = audio.createBufferSource();
    source.buffer = voiceBuffer({ audio, base64: result.audio });
    source.connect(audio.destination);
    source.onended = () => {
      if (speakerPlayback?.audio === audio) stopSpeakerSample();
    };
    source.start();
  } catch (error) {
    if (speakerPlayback?.audio === audio) {
      stopSpeakerSample();
      failure(error);
    }
  }
}

function updateSpeakerProfile({ voice, forget }) {
  stopSpeakerSample();
  const heading = forget ? "Forget speaker?" : voice.id ? "Rename speaker" : "Remember this voice";
  modal(`<form id="updateSpeaker"><div class="stack"><h2>${heading}</h2>
  ${
    forget
      ? `<p>Remove the saved voice and sample for ${esc(voice.name)} from this computer? Existing transcripts keep their speaker names.</p>`
      : `<label class="column">Name<input id="profileName" autocomplete="off" required maxlength="80" value="${esc(voice.name)}"></label>
   <small>${
     voice.id
       ? "Suggestions for future recordings will use the new name. Existing transcripts stay unchanged."
       : "Label this recording and save a voice profile with up to 12 seconds of audio on this computer. Future recordings can suggest this name."
   }</small>`
  }
  </div><div class="actions"><button type="button" data-close>Cancel</button>
  <button id="submitProfile" type="submit" class="${forget ? "danger" : "accent"}">${forget ? "Forget speaker" : "Save"}</button></div></form>`);
  $("profileName")?.select();
  $("updateSpeaker").onsubmit = async (event) => {
    event.preventDefault();
    $("submitProfile").disabled = true;
    const name = $("profileName")?.value.trim();
    try {
      if (voice.id) {
        await engine({ command: "voiceLibrary", action: forget ? "forget" : "rename", id: voice.id, name });
      } else {
        await engine({ command: "editTranscriptSpeaker", ...voiceRecording(voice), name, remember: true });
      }
      clearVoiceReview();
      $("sheet").close();
      await loadSpeakers(init.outputRoot);
    } catch (error) {
      failure(error);
    }
  };
}

async function jumpToSpeaker(voice) {
  const item = library.find((take) => take.directory === voice.directory);
  if (!item) throw Error("Reopen the recording from Library to refresh its location.");
  await openEditor(item);
  if (!take || take.directory !== item.directory) return;
  document.querySelector('[data-tab="text"]').click();
  openTextPane("captions");
  await seek(voice.start);
}

function speakerRow({ voice, index }) {
  const label = voice.name || `Unknown voice ${index + 1}`;
  const preview = voice.duration ? voice.title : "No voice sample";
  const detail = voice.id
    ? preview
    : `${voice.recordings} recording${voice.recordings === 1 ? "" : "s"} · ${preview}`;
  return `<div class="line preferenceRow savedSpeaker" data-voice-row="${index}">
    <button class="sampleButton" aria-label="Listen to ${esc(label)}" aria-pressed="false" ${voice.duration ? "" : "disabled"}>${icon("play")}</button>
    <div class="column grow"><b class="ellipsis">${esc(label)}</b>
    <small class="ellipsis" title="${esc(detail)}">${esc(detail)}</small>
    ${voice.text ? `<span class="sampleQuote">${esc(voice.text)}</span>` : ""}</div>
    <div class="row">${
      voice.id
        ? `<button data-name-voice>Rename…</button>
    <button data-forget-voice class="quiet" title="Forget speaker…" aria-label="Forget ${esc(label)}">${icon("trash")}</button>`
        : `<button data-source-voice>Open</button><button data-name-voice>Remember…</button>`
    }</div>
  </div>`;
}

async function loadSpeakers(root) {
  const target = $("speakerLibrary");
  if (!target) return;
  stopSpeakerSample();
  const { speakers } = await engine({ command: "voiceLibrary", action: "list" });
  if (!target.isConnected) return;
  let section = "saved";
  if (voiceReview?.root !== root) clearVoiceReview();
  let scanning = false;
  function paint() {
    stopSpeakerSample();
    const saved = section === "saved";
    const found = voiceReview?.found ?? [];
    const items = saved ? speakers : found;
    const empty = saved
      ? [
          "No saved speakers yet",
          "Open a transcript, click a speaker’s name, then choose Remember this voice on this computer.",
        ]
      : scanning
        ? ["Detecting voices…", "Checking transcribed recordings on this computer."]
        : voiceReview
          ? ["No new voices", "A speaker needs at least three seconds of clear speech in a transcript."]
          : [
              "Find familiar voices",
              "Detect voices checks your transcribed recordings on this computer. You choose which voices to save.",
            ];
    target.innerHTML = `<div class="line voiceHeader">${segment({
      key: "voice-section",
      value: section,
      values: [
        { id: "saved", label: `Saved · ${speakers.length}` },
        { id: "review", label: `To review · ${found.length}` },
      ],
    })}
    <button class="accent" id="detectVoices" ${scanning ? "disabled" : ""}>${icon("zoom")}${scanning ? "Detecting…" : "Detect voices"}</button></div>
    ${!saved && voiceReview ? `<small>${voiceReview.scanned} transcribed · ${voiceReview.known} recognized · ${voiceReview.insufficient} without a clear sample</small>` : ""}
    <div class="prefGroup">${
      items.length
        ? items.map((voice, index) => speakerRow({ voice, index })).join("")
        : `<div class="emptySpeakers column">${icon("mic")}<b>${empty[0]}</b><small>${empty[1]}</small></div>`
    }</div>`;
    for (const button of target.querySelectorAll("[data-voice-section]"))
      button.onclick = () => {
        section = button.dataset.voiceSection;
        paint();
      };
    for (const row of target.querySelectorAll("[data-voice-row]")) {
      const voice = items[Number(row.dataset.voiceRow)];
      const button = row.querySelector(".sampleButton");
      button.onclick = () => playSpeakerSample({ button, voice }).catch(failure);
      row.querySelector("[data-name-voice]").onclick = () => updateSpeakerProfile({ voice, forget: false });
      if (voice.id)
        row.querySelector("[data-forget-voice]").onclick = () =>
          updateSpeakerProfile({ voice, forget: true });
      else row.querySelector("[data-source-voice]").onclick = () => jumpToSpeaker(voice).catch(failure);
    }
    $("detectVoices").onclick = async () => {
      scanning = true;
      section = "review";
      clearVoiceReview();
      paint();
      try {
        const result = await engine({ command: "voiceLibrary", action: "detect", root });
        if (target.isConnected) voiceReview = { root, ...result };
      } catch (error) {
        failure(error);
      } finally {
        scanning = false;
        if (target.isConnected) paint();
      }
    };
  }
  paint();
}
