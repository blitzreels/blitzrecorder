"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  cameraTiles,
  outputFraming,
  formatsAfterSwitch,
  stackedArrangement,
  sideArrangement,
  popoutArrangement,
} = require("../ui/output-formats.js");

const wide = "YouTube 16:9",
  vertical = "Shorts 9:16",
  square = "Square 1:1";
const ratios = { screenAspect: 16 / 9, cameraAspect: 16 / 9 };
const layouts = [wide, vertical, square];
const sizeFor = (layout) => ({
  canvasWidth: layout === wide ? 1920 : 1080,
  canvasHeight: layout === vertical ? 1920 : 1080,
});
const switchTo = ({ state, from, to }) => formatsAfterSwitch({ state, from, to, size: sizeFor(to), ratios });

test("each format keeps its own titles and scenes while audio, cuts and captions remain shared", () => {
  const state = {
    scene: {
      ...sizeFor(wide),
      screenEnabled: true,
      cameraEnabled: true,
      cameraFrame: { x: 0.69, y: 0.05, width: 0.28, height: 0.28 },
      renderSettings: { exportFps: 60 },
    },
    extras: {
      textOverlays: [{ text: "My film" }],
      segments: [
        {
          time: 3,
          layout: { screenEnabled: false, cameraEnabled: true, secondCameraEnabled: true, cameraAngle: 2 },
        },
      ],
      microphoneVolume: 1,
    },
    cuts: [{ start: 1, end: 1.75 }],
    captions: { isEnabled: true },
  };
  const expected = structuredClone(state);
  const a = switchTo({ state, from: wide, to: vertical });
  assert.equal(a.scene.cameraFrame.y, 0.5);
  assert.equal(a.extras.segments[0].layout.secondCameraFrame.y, 0.5);
  a.extras.segments[0].layout.cameraAngle = 1;
  a.extras.textOverlays[0].text = "Portrait";
  a.extras.microphoneVolume = 0.72;
  a.scene.renderSettings = { exportFps: 24 };
  assert.deepEqual(state, expected);
  const b = switchTo({ state: a, from: vertical, to: square });
  assert.equal(b.extras.textOverlays[0].text, "My film");
  assert.equal(b.extras.segments[0].layout.cameraAngle, 2);
  assert.equal(b.extras.microphoneVolume, 0.72);
  b.extras.textOverlays[0].text = "Square";
  let active = b,
    from = square;
  for (let turn = 0; turn < 8; turn++) {
    for (const to of layouts) {
      active = switchTo({ state: active, from, to });
      from = to;
      assert.equal(
        active.extras.textOverlays[0].text,
        { [wide]: "My film", [vertical]: "Portrait", [square]: "Square" }[to],
      );
      assert.equal(active.extras.segments[0].layout.cameraAngle, to === vertical ? 1 : 2);
      assert.equal(active.scene.renderSettings.exportFps, 24);
      assert.equal(active.extras.microphoneVolume, 0.72);
      assert.deepEqual(active.cuts, state.cuts);
      assert.deepEqual(active.captions, state.captions);
      if (to === wide) assert.deepEqual(active.scene.cameraFrame, state.scene.cameraFrame);
      const { original, versions } = active.extras.outputFormats;
      assert.equal(original, wide);
      assert.deepEqual(
        versions.map((row) => row.layout).sort(),
        layouts.filter((layout) => layout !== to).sort(),
      );
      for (const row of versions) {
        assert.ok(!row.extras.outputFormats);
        assert.ok(!row.scene.renderSettings);
        assert.ok(!row.extras.microphoneVolume);
      }
    }
  }
});

test("three-source panels and dual-camera layouts keep visible tiles within the frame without overlap", () => {
  for (const layout of layouts)
    for (const withScreen of [true, false]) {
      for (const screenAspect of [9 / 16, 1, 16 / 9, 32 / 9])
        for (const cameraAspect of [9 / 16, 1, 4 / 3, 16 / 9]) {
          const tiles = cameraTiles({ layout, withScreen, screenAspect, cameraAspect });
          const frames = [tiles.cameraFrame, tiles.secondCameraFrame];
          if (withScreen) frames.push(tiles.screenFrame);
          for (const frame of frames) {
            assert.ok(frame.x >= 0 && frame.y >= 0 && frame.width > 0 && frame.height > 0);
            assert.ok(frame.x + frame.width < 1.00001 && frame.y + frame.height < 1.00001);
            for (const other of frames) {
              if (frame === other) continue;
              assert.ok(
                frame.x + frame.width <= other.x + 0.00001 ||
                  other.x + other.width <= frame.x + 0.00001 ||
                  frame.y + frame.height <= other.y + 0.00001 ||
                  other.y + other.height <= frame.y + 0.00001,
              );
            }
          }
        }
    }
});

test("wide presets retain camera side and camera-only clips fill the canvas", () => {
  const source = {
    screenEnabled: true,
    cameraEnabled: true,
    screenFrame: { x: 0, y: 0, width: 0.62, height: 1 },
    cameraFrame: { x: 0.62, y: 0, width: 0.38, height: 1 },
  };
  const result = outputFraming({ layout: wide, source, ratios });
  assert.equal(result.screenFrame.x, 0);
  assert.equal(result.screenFrame.width, result.cameraFrame.x);
  const solo = outputFraming({ layout: vertical, source: { ...source, screenEnabled: false }, ratios });
  assert.deepEqual(solo.cameraFrame, { x: 0, y: 0, width: 1, height: 1 });
  assert.equal(solo.screenEnabled, false);
});

test("camera arrangements keep the panel below the screen with a separate pop out region", () => {
  for (const screenHeight of [0.3, 0.5, 0.75]) {
    for (const headroom of [0.1, 0.2, 0.45]) {
      const { screenFrame, cameraFrame, cameraShape } = stackedArrangement({
        screenHeight,
        headroom,
        cameraFirst: true,
      });
      assert.equal(cameraShape, "popout");
      assert.equal(screenFrame.y, 0);
      assert.ok(Math.abs(cameraFrame.y + cameraFrame.height * headroom - screenHeight) < 1e-6);
      assert.ok(Math.abs(cameraFrame.y + cameraFrame.height - 1) < 1e-6);
    }
    const reversed = stackedArrangement({ screenHeight, headroom: 0, cameraFirst: true });
    assert.equal(reversed.screenFrame.y, 1 - screenHeight);
    assert.equal(reversed.cameraFrame.y, 0);
  }
  assert.equal(sideArrangement({ cameraWidth: 0.29, cameraFirst: false }).cameraFrame.x, 0.71);
  assert.equal(popoutArrangement({ layout: wide, source: null }).cameraFrame.width, 0.28);
  assert.equal(popoutArrangement({ layout: vertical, source: null }).cameraFrame.width, 1);
});
