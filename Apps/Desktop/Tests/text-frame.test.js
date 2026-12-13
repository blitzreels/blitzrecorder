"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { resizedText, captionCoordinates } = require("../ui/text-frame.js");
const frame = { x: 0.25, y: 0.25, width: 0.5, height: 0.5 };

test("a moved overlay stays on the canvas in each direction and preserves size", () => {
  assert.deepEqual(resizedText({ frame, handle: "", dx: -2, dy: 1 }), { ...frame, x: 0, y: 0.5 });
  assert.deepEqual(resizedText({ frame, handle: "", dx: 2, dy: -1 }), { ...frame, x: 0.5, y: 0 });
  assert.deepEqual(captionCoordinates(frame), [
    [0.25, 0.25],
    [0.5, 0.5],
  ]);
  assert.equal(resizedText({ frame, handle: "", dx: NaN, dy: 1 }), frame);
});

test("eight handles keep opposite edges fixed and use Mac's minimum overlay size", () => {
  for (const handle of ["n", "s", "e", "w", "nw", "ne", "se", "sw"]) {
    const fromLeft = handle.includes("w"),
      fromTop = handle.includes("n");
    const box = resizedText({ frame, handle, dx: fromLeft ? 1 : -1, dy: fromTop ? 1 : -1 });
    const close = ({ value, expected }) => assert.ok(Math.abs(value - expected) < 1e-8);
    close({ value: box.width, expected: /e|w/.test(handle) ? 0.04 : 0.5 });
    close({ value: box.height, expected: /n|s/.test(handle) ? 0.025 : 0.5 });
    close({ value: fromLeft ? box.x + box.width : box.x, expected: fromLeft ? 0.75 : 0.25 });
    close({ value: fromTop ? box.y + box.height : box.y, expected: fromTop ? 0.75 : 0.25 });
  }
});
