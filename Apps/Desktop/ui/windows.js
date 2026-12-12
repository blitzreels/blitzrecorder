"use strict";

let liveTake;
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
      const result = await win({ cmd });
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
    case "saveEdit": {
      const source = playback;
      if (!source || take?.directory !== directory) throw Error("Open the recording before editing.");
      const style = await winStyle({ ...args, inputs: source.inputs });
      const timing = await engine({ command: "computeTimeMap", duration: source.durationSec, cuts });
      await engine({
        command: "saveDesktopEdit",
        userEdit: true,
        directory,
        scene,
        extras,
        captions,
        cuts,
        zoomEvents: args.zoomEvents,
      });
      await win({ cmd: "reloadKeptRanges", directory });
      await win({ cmd: "setSceneStyle", directory, ...style });
      return timing;
    }
    case "exportTake": {
      const style = await winStyle({ ...args, inputs: playback.inputs, exporting: true });
      style.graphics = args.graphics;
      if (captions?.isEnabled && captions.cues.length) {
        const { cueCount } = await engine({ command: "exportSrt", directory, captions, cuts, duration });
        Object.assign(style, {
          burnCaptions: cueCount > 0,
          captionSize: ["small", "medium", "large"].indexOf(captions.size),
          captionPosition: Number(captions.position === "top"),
          captionStyle: Number(captions.style === "background"),
        });
      }
      return win({ cmd, directory, editedDuration: map.editedDuration, ...style });
    }
    case "startPreview":
    case "startRecording": {
      const camera = init.devices.camera.find((device) => device.id === args.camera);
      const style = await winStyle({ scene, extras, inputs: { screen: args.display, camera } });
      const reply = await win({
        cmd,
        ...style,
        targetIndex: args.display?.index ?? -1,
        camera: !!args.camera,
        cameraId: args.camera,
        mic: !!args.mic,
        microphoneId: args.mic,
        systemAudio: !!args.systemAudio,
        outputId: args.systemAudio,
        fps: args.fps,
        minimize: args.minimize,
      });
      if (cmd === "startRecording") {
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
    case "switchScene": {
      const { time } = await win({ cmd: "recordingPosition" });
      const segments = liveTake.extras.segments;
      if (segments.length && time - segments.at(-1).time < 0.05) segments.pop();
      segments.push({ time, layout: args.layout });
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
