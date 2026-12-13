"use strict";

let liveTake, recordingInputs;
const win = ({ cmd, ...args }) => request({ nativeCommand: cmd, ...args });

function winStyle({ scene, extras, directory, zoomEvents = [], inputs, exporting = false }) {
  return engine({
    command: "resolveDesktopScene",
    directory,
    scene,
    extras,
    zoomEvents,
    inputs,
    exporting,
    editedDuration: exporting ? map.editedDuration : 0,
  });
}

async function windowsCommand({ cmd, args }) {
  const { directory, scene, extras, captions, cuts } = args;
  switch (cmd) {
    case "importVideo": {
      const result = await win({ cmd, batch: args.batch === true });
      if (result.takeDir && result.title) {
        await engine({ command: "renameRecording", directory: result.takeDir, title: result.title });
      }
      return result;
    }
    case "metadata":
      return engine({ command: "desktopMetadata", directory });
    case "rename":
      return engine({ command: "renameRecording", directory, title: args.title });
    case "openTakePlayback": {
      const info = await win({ cmd: "inspectTake", directory });
      const style = await winStyle({ ...args, inputs: info.inputs });
      const media = await win({ cmd, directory, ...style });
      return { ...media, ...info };
    }
    case "setSceneStyle": {
      const info = playback;
      if (!info || take?.directory !== directory) return;
      const style = await winStyle({ ...args, inputs: info.inputs });
      if (playback === info && take?.directory === directory) await win({ cmd, directory, ...style });
      return;
    }
    case "previewCuts": {
      const timing = await engine({ command: "computeTimeMap", duration: playback.durationSec, cuts });
      if (timing.editedDuration < 0.1) throw Error("Keep at least 0.1 seconds of your recording.");
      await win({ cmd, directory, keptRanges: timing.keptRanges });
      return timing;
    }
    case "saveEdit": {
      const source = playback;
      if (!source || take?.directory !== directory) throw Error("Open the recording before editing.");
      const style = await winStyle({ ...args, inputs: source.inputs });
      const timing = await engine({ command: "computeTimeMap", duration: source.durationSec, cuts });
      const result = await engine({
        command: "saveDesktopEdit",
        userEdit: true,
        baseRevision: args.baseRevision,
        directory,
        scene,
        extras,
        captions,
        cuts,
        zoomEvents: args.zoomEvents,
      });
      await win({ cmd: "reloadKeptRanges", directory });
      await win({ cmd: "setSceneStyle", directory, ...style });
      return { ...timing, editRevision: result.editRevision };
    }
    case "exportTake": {
      const style = await winStyle({ ...args, inputs: playback.inputs, exporting: true });
      style.graphics = args.graphics;
      style.voiceToken = args.voiceToken;
      style.musicDucking = args.musicDucking;
      style.needsVoice = !!(take.microphonePath && extras.voiceCleanup?.isEnabled);
      if (args.captionLayer) style.captionLayer = args.captionLayer;
      return win({ cmd, directory, editedDuration: map.editedDuration, ...style });
    }
    case "startPreview":
    case "startRecording": {
      const devices = args.camera ? [args.camera, ...(args.extraCameraIds || [])] : [];
      const feeds = Object.fromEntries(
        devices.map((id, index) => [
          index ? "camera-" + (index + 1) : "camera",
          init.devices.camera.find((device) => device.id === id),
        ]),
      );
      const previewing = cmd === "startPreview";
      const region = args.region;
      const display = region ? { ...args.display, width: region.width, height: region.height } : args.display;
      const style = await winStyle({ scene, extras, inputs: { screen: display, ...feeds } });
      const reply = await win({
        cmd,
        ...style,
        targetIndex: args.display?.index ?? -1,
        useRegion: !!region,
        regionX: region?.x,
        regionY: region?.y,
        regionWidth: region?.width,
        regionHeight: region?.height,
        regionSourceWidth: region?.sourceWidth,
        regionSourceHeight: region?.sourceHeight,
        camera: !!args.camera,
        cameraId: previewing ? devices[style.cameraAngle - 1] : args.camera,
        extraCameraIds: previewing
          ? style.secondCameraEnabled
            ? [devices[style.secondCameraAngle - 1]]
            : []
          : args.extraCameraIds,
        mic: !!args.mic,
        microphoneId: args.mic,
        extraMicrophoneIds: args.extraMicrophoneIds,
        systemAudio: !!args.systemAudio,
        outputId: args.systemAudio,
        fps: args.fps,
        screenBitrate: args.screenBitrate,
        cameraFloor: args.cameraFloor,
        cameraScale: args.cameraScale,
        includesRecorderUI: args.includesRecorderUI,
        liveNotes: args.liveNotes,
        monitorRecording: args.monitorRecording,
        readsScreen: args.readsScreen,
        minimize: args.minimize,
      });
      if (cmd === "startRecording") {
        recordingInputs = { screen: display, ...feeds };
        liveTake = {
          command: "saveDesktopEdit",
          scene: copy(scene),
          extras: copy(extras),
          directory: reply.takeDir,
          cuts: [],
        };
        try {
          await engine(liveTake);
        } catch (error) {
          await win({ cmd: "stopRecording" });
          throw error;
        }
      }
      return reply;
    }
    case "monitorRecording": {
      if (!args.enabled) return win({ cmd, enabled: false });
      const style = await winStyle({ scene, extras, inputs: recordingInputs });
      return win({ cmd, ...style, enabled: true });
    }
    case "switchScene": {
      const { time } = await win({ cmd: "recordingPosition" });
      const segments = liveTake.extras.segments;
      if (segments.length && time - segments.at(-1).time < 0.05) segments.pop();
      segments.push({ time, layout: args.layout, transition: args.transition });
      await engine(liveTake);
      return { time };
    }
    case "closePlayback":
      await win({ cmd: "stopPreview" });
      return win({ cmd });
    default:
      return win({ cmd, ...args });
  }
}
