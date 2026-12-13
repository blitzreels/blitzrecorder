"use strict";

const videoNames = { screen: "Screen", camera: "Camera" };
const isHidden = (key) => !!edit.extras.hiddenVideoSources?.includes(videoNames[key]);
const volumeKey = (key) => key + "Volume";

function toggleSound(key) {
  const name = volumeKey(key);
  const levels = (edit.extras.unmutedVolumes ||= {});
  const level = edit.extras[name];
  if (level) levels[key] = level;
  edit.extras[name] = level ? 0 : levels[key] || 1;
}

function trackControl({ key, name }) {
  const video = !!videoNames[key];
  const present = video
    ? !isHidden(key)
    : key === "music"
      ? !edit.extras.music.muted
      : !!edit.extras[volumeKey(key)];
  const glyph = video ? (present ? "eye" : "privacy") : present ? "audio" : "muted";
  const action = video ? (present ? "Hide" : "Show") : present ? "Mute" : "Unmute";
  return tool({ id: "toggle" + key, glyph, label: action + " " + name + " for the entire recording" });
}

function toggleSource(key) {
  if (!key || !playback) return;
  if (key === "music") return updateMusic({ ...edit.extras.music, muted: !edit.extras.music.muted });
  if (audioKeys[key]) {
    change(() => toggleSound(key));
  } else {
    const next = new Set(edit.extras.hiddenVideoSources);
    if (isHidden(key)) next.delete(videoNames[key]);
    else {
      const other = key === "screen" ? "camera" : "screen";
      const scenes = [{ layout: edit.scene }, ...edit.extras.segments];
      if (
        scenes.some(
          ({ layout }) =>
            !(layout.pauseMessage ?? edit.extras.pauseMessage) &&
            (layout[key + "Enabled"] ?? edit.scene[key + "Enabled"]) &&
            (!has(other) || isHidden(other) || !(layout[other + "Enabled"] ?? edit.scene[other + "Enabled"])),
        )
      )
        return notify("Keep one video track visible in each scene.");
      next.add(videoNames[key]);
    }
    change(() => {
      edit.extras.hiddenVideoSources = [...next];
    });
  }
  inspector();
}

function sourceLanes(lane) {
  if (sourceTracksHidden()) return "";
  const result = [];
  if (has("screen"))
    result.push(
      lane({
        name: "Screen",
        glyph: "screen",
        kind: "media screen",
        track: "screen",
        body: videoTiles("screen"),
      }),
    );
  const angles = cameraChoices();
  for (const angle of angles) {
    const track = angle.id === 1 ? "camera" : "camera-" + angle.id;
    result.push(
      lane({
        name: angles.length > 1 ? esc(angle.label) : "Camera",
        glyph: "camera",
        kind: "media " + track,
        track: angle.id === 1 ? "camera" : "",
        body: videoTiles(track),
      }),
    );
  }
  for (const [key, name] of Object.entries(audioKeys)) {
    if (!has(key)) continue;
    result.push(
      lane({
        name,
        glyph: "audio",
        kind: "audio" + (edit.extras[volumeKey(key)] ? "" : " muted"),
        track: key,
        body: `<canvas data-wave="${key}" width="1000" height="44"></canvas>`,
      }),
    );
  }
  return result.join("");
}

function bindSourceLanes() {
  for (const label of all("[data-track-label]")) {
    const key = label.dataset.trackLabel;
    label.onclick = (e) => {
      if (e.target.closest("button")) return;
      clearRange();
      selectedTrack = key;
      showRange();
    };
    click({ id: "toggle" + key, run: () => toggleSource(key) });
  }
  const media = playback;
  for (const canvas of all("[data-wave]")) {
    if (canvas.dataset.wave === "systemAudio" && has("microphone")) {
      media.systemAnalysis ||= native({ cmd: "audioLevels", ...project(), source: "systemAudio" })
        .then((result) => wavePeaks(result.rmsDb))
        .catch(() => []);
      media.systemAnalysis.then((peaks) => {
        if (media === playback && canvas.isConnected) paintWave({ canvas, peaks });
      });
    } else {
      audioLevels()
        .then(() => {
          if (media === playback && canvas.isConnected) paintWave({ canvas, peaks: media.peaks });
        })
        .catch((error) => (canvas.title = error.message));
    }
  }
}

function wavePeaks(values) {
  const count = Math.min(300, values.length);
  const peaks = Array(count).fill(0);
  for (let i = 0; i < values.length; i++) {
    const bin = Math.floor((i * count) / values.length);
    peaks[bin] = Math.max(peaks[bin], Math.pow(10, values[i] / 20));
  }
  const max = Math.max(0.01, ...peaks);
  return peaks.map((v) => v / max);
}

function paintWave({ canvas, peaks }) {
  if (!railTime || !peaks.length) return;
  const ctx = canvas.getContext("2d");
  ctx.clearRect(0, 0, 1000, 44);
  ctx.fillStyle = "#4bcda5";
  const count = Math.max(1, Math.round((peaks.length * railTime.length) / duration));
  const step = 1000 / count;
  for (let i = 0; i < count; i++) {
    const raw = railTime.source({ time: ((i + 0.5) * railTime.length) / count });
    const v = peaks[Math.min(peaks.length - 1, Math.floor((raw / duration) * peaks.length))];
    ctx.fillRect(step * i, 22 - 20 * v, Math.max(1, step - 1), Math.max(1, 40 * v));
  }
}
