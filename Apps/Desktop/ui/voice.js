"use strict";

const voiceDefaults = {
  isEnabled: false,
  strength: 0.65,
  normalizesSpeech: true,
  ducksMusic: false,
  method: "noiseFilter",
  enhancesVoice: false,
};
const voiceStrengths = [
  { id: 0, label: "Off", detail: "Leaves the background as it is. Right for quiet rooms." },
  { id: 0.35, label: "Light", detail: "Takes the edge off hum and hiss. Your voice stays fully natural." },
  { id: 0.65, label: "Medium", detail: "Removes most steady background noise. Right for most rooms." },
  { id: 0.9, label: "Strong", detail: "For loud fans or air conditioning. Speech can sound a little thin." },
];

let voiceJob;
let voiceSequence = 0;
let voiceBefore = false;

function voiceOptions() {
  return { ...voiceDefaults, ...edit.extras.voiceCleanup };
}

function voiceStatus() {
  if (!voiceJob) return "";
  if (voiceJob.error)
    return `<small role="alert">${esc(voiceJob.error.message)}</small>
    <button id="retryVoice" class="quiet">${icon("refresh")}Retry</button>`;
  if (!voiceJob.token)
    return `<small id="voiceProgress" role="status">Cleaning microphone… ${voiceJob.percent}%</small>`;
  return `<span>Compare</span>${choices({ key: "listen", values: ["before", "after"], value: voiceBefore ? "before" : "after" })}
    <small>Switch while playing to hear the difference. Exports always use After.</small>`;
}

function voicePanel() {
  if (!take?.microphonePath) return "";
  const options = voiceOptions();
  const level = voiceStrengths.reduce((best, item) =>
    Math.abs(options.strength - item.id) < Math.abs(options.strength - best.id) ? item : best,
  );
  const isolate = options.method === "voiceIsolation";
  const choices = [...voiceStrengths, { id: "voiceIsolation", label: "Voice only" }];
  const controls = options.isEnabled
    ? `
    ${segment({ key: "noise", values: choices, value: isolate ? "voiceIsolation" : level.id })}
    <small>${isolate ? "Focus on speech in a noisy room. Other voices may still be audible." : level.detail}</small>
    ${toggle({ id: "enhancesVoice", label: "Studio voice", on: options.enhancesVoice })}
    <small>Soften harsh “s” sounds and bring speech to podcast volume.</small>
    ${toggle({ id: "normalizesSpeech", label: "Even out speech volume", on: options.normalizesSpeech })}
    <div class="column" id="voiceStatus">${voiceStatus()}</div>`
    : "";
  return `<h3>Voice cleanup</h3>
    ${toggle({ id: "cleanVoice", label: "Clean up microphone", on: options.isEnabled })}
    <small>Reduce steady background noise. The original microphone track stays intact.</small>${controls}`;
}

function bindVoiceStatus() {
  if ($("retryVoice"))
    click({
      id: "retryVoice",
      run: () => {
        voiceJob = null;
        return synchronizeVoice();
      },
    });
  all("[data-listen]").forEach((button) => {
    button.onclick = async () => {
      const job = voiceJob;
      if (!job?.token) return;
      const before = button.dataset.listen === "before";
      try {
        await native({ cmd: "monitorVoice", ...project(), token: before ? "" : job.token });
        if (job !== voiceJob) return;
        voiceBefore = before;
        showVoiceStatus();
      } catch (error) {
        failure(error);
      }
    };
  });
}
function showVoiceStatus() {
  if (!$("voiceStatus")) return;
  $("voiceStatus").innerHTML = voiceStatus();
  bindVoiceStatus();
}
function voiceProgress({ job, value }) {
  if (job !== voiceJob?.id) return;
  voiceJob.percent = Math.round(value * 100);
  if ($("voiceProgress")) $("voiceProgress").textContent = `Cleaning microphone… ${voiceJob.percent}%`;
}

function synchronizeVoice() {
  if (!take?.microphonePath || !playback || page() === "capture") return;
  const options = voiceOptions();
  const enabled = options.isEnabled;
  const signature = JSON.stringify([
    opening,
    options.method,
    options.strength,
    options.normalizesSpeech,
    options.enhancesVoice,
  ]);
  if (enabled && voiceJob?.signature === signature) return voiceJob.promise;
  const old = voiceJob;
  voiceBefore = false;
  voiceJob = null;
  if (!enabled) {
    if (old) return native({ cmd: "monitorVoice", ...project(), token: "" }).catch(failure);
    return;
  }
  const job = { id: String(++voiceSequence), signature, token: "", percent: 0, opening };
  voiceJob = job;
  showVoiceStatus();
  job.promise = (async () => {
    try {
      const { token } = await native({ cmd: "prepareVoice", ...project(), job: job.id, ...options });
      if (voiceJob !== job || opening !== job.opening) return;
      if (!token) throw Error("No processed voice was returned.");
      await native({ cmd: "monitorVoice", ...project(), token });
      if (voiceJob !== job || opening !== job.opening) return;
      job.token = token;
    } catch (error) {
      if (voiceJob !== job || opening !== job.opening) return;
      job.error = error;
      notify(error.message);
    }
    showVoiceStatus();
  })();
  return job.promise;
}

async function exportVoice() {
  const options = voiceOptions();
  if (!take?.microphonePath || !options.isEnabled) return "";
  await synchronizeVoice();
  if (!voiceJob?.token) throw voiceJob?.error || Error("The microphone could not be processed.");
  return voiceJob.token;
}

function bindVoice() {
  function update(patch) {
    change(() => {
      edit.extras.voiceCleanup = { ...voiceOptions(), ...patch };
    });
    inspector();
  }
  click({
    id: "cleanVoice",
    run: () => {
      const options = voiceOptions();
      const first =
        !edit.extras.voiceCleanup ||
        Object.keys(voiceDefaults).every((key) => options[key] === voiceDefaults[key]);
      update({ isEnabled: !options.isEnabled, enhancesVoice: first || options.enhancesVoice });
    },
  });
  for (const id of ["normalizesSpeech", "enhancesVoice"])
    if ($(id)) click({ id, run: () => update({ [id]: !voiceOptions()[id] }) });
  all("[data-noise]").forEach(
    (button) =>
      (button.onclick = () =>
        update(
          button.dataset.noise === "voiceIsolation"
            ? { strength: 0.9, method: "voiceIsolation" }
            : { strength: Number(button.dataset.noise), method: "noiseFilter" },
        )),
  );
  bindVoiceStatus();
}

async function musicDucking(voiceToken) {
  const song = edit.extras.music;
  if (!voiceOptions().ducksMusic || !song || song.muted || !song.volume) return [];
  let source;
  if (take.microphonePath && edit.extras.microphoneVolume) source = "microphone";
  else if (take.systemAudioPath && edit.extras.systemAudioVolume) source = "systemAudio";
  else return [];
  const { rmsDb } = await native({
    cmd: "audioLevels",
    ...project(),
    source,
    voiceToken: source === "microphone" ? voiceToken : "",
  });
  const result = await engine({ command: "musicDucking", rmsDb, cuts: edit.cuts, duration });
  return result.ranges;
}
