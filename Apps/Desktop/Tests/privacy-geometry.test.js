"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { maskBox, maskPoint, maskGesture, maskTime } = require("../ui/privacy-geometry");
const { clipClock } = require("../ui/clip-timing");

test("a drawn box stays on the same source pixels through a crop and a zoom", () => {
  const frame = { x: 0.25, y: 0, width: 0.75, height: 1 };
  const layer = { frame, uv: { x: 0.5, y: 0, width: 0.1875, height: 0.5 } };
  const first = maskPoint({ layer, point: { x: 0.8125, y: 0.5 } });
  const point = maskPoint({ layer, point: { x: 0.4375, y: 0.25 } });
  const mask = maskGesture({ first, point, handle: "", original: null });
  assert.deepEqual(mask, { x: 0.546875, y: 0.125, width: 0.09375, height: 0.125 });
  assert.deepEqual(maskBox({ mask, layer }), { x: 0.4375, y: 0.25, width: 0.375, height: 0.25 });
  const full = { x: 0, y: 0, width: 1, height: 1 };
  assert.deepEqual(maskBox({ mask, layer: { frame: full, uv: full } }), mask);
  assert.equal(maskBox({ mask: { ...mask, x: 0 }, layer }), null);
  assert.equal(maskPoint({ layer: { ...layer, circle: true }, point: { x: 0.25, y: 0 } }).inside, false);
});

test("resizing respects the opposite corner and moving stops at the raw frame edge", () => {
  const original = { x: 0.25, y: 0.25, width: 0.25, height: 0.25 };
  const move = { original, first: { x: 0.5, y: 0.5 }, point: { x: 0, y: 1 } };
  assert.deepEqual(maskGesture({ ...move, handle: "" }), { ...original, x: 0, y: 0.75 });
  assert.deepEqual(maskGesture({ ...move, handle: "sw" }), { x: 0, y: 0.25, width: 0.5, height: 0.75 });
  const result = maskGesture({ ...move, handle: "ne" });
  assert.ok(Math.abs(result.height - 0.005) < 1e-8 && Math.abs(result.width - 0.005) < 1e-8);
});

test("a new mask lasts thirty edited seconds or uses the chosen interval", () => {
  const keptRanges = [
    { takeStart: 2, takeEnd: 32, outputStart: 0, outputEnd: 30 },
    { takeStart: 45, takeEnd: 60, outputStart: 30, outputEnd: 45 },
  ];
  const clock = clipClock({
    timing: { keptRanges, takeDuration: 60, editedDuration: 45 },
    showRemoved: false,
  });
  assert.deepEqual(maskTime({ clock, playhead: 2, selection: null }), { start: 2, end: 32 });
  assert.deepEqual(maskTime({ clock, playhead: 4, selection: null }), { start: 4, end: 47 });
  assert.deepEqual(maskTime({ clock, playhead: 56, selection: null }), { start: 17, end: 60 });
  assert.deepEqual(maskTime({ clock, playhead: 56, selection: { start: 3, end: 6 } }), { start: 3, end: 6 });
});
