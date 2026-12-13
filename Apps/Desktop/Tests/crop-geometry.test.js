"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { baseCrop, cropRect, cropControl, dragCrop } = require("../ui/crop-geometry.js");
const zero = { x: 0, y: 0 };
const almost = ({ value, expected }) =>
  assert.ok(Math.abs(value - expected) < 1e-8, `${value} differed from ${expected}`);
test("a crop starts at aspect fill and resets to a centered frame", () => {
  const base = baseCrop({ sourceAspect: 16 / 9, frameAspect: 1 });
  assert.deepEqual(cropRect({ base, amount: zero, position: zero }), {
    x: 7 / 32,
    y: 0,
    width: 9 / 16,
    height: 1,
  });
  assert.deepEqual(cropControl({ base, box: cropRect({ base, amount: zero, position: zero }) }), {
    amount: zero,
    position: zero,
  });
});

test("moving and resizing all eight handles preserves aspect and round trips through desktop controls", () => {
  for (const sourceAspect of [9 / 16, 1, 16 / 9, 32 / 9])
    for (const frameAspect of [9 / 16, 1, 4 / 3, 16 / 9]) {
      const base = baseCrop({ sourceAspect, frameAspect });
      const box = cropRect({ base, amount: { x: 0.32, y: 0.32 }, position: { x: -0.56, y: 0.44 } });
      for (const handle of ["", "nw", "n", "ne", "e", "se", "s", "sw", "w"])
        for (const dx of [-5, -0.05, 0, 0.32, 9]) {
          const edited = dragCrop({ base, box, handle, dx, dy: -dx / 2 });
          const control = cropControl({ base, box: edited });
          const stored = cropRect({ base, ...control });
          for (const key of ["x", "y", "width", "height"])
            almost({ value: edited[key], expected: stored[key] });
          almost({ value: (stored.width * sourceAspect) / stored.height, expected: frameAspect });
          assert.ok(
            stored.x >= 0 &&
              stored.y >= 0 &&
              stored.x + stored.width <= 1.00001 &&
              stored.y + stored.height <= 1.00001,
          );
          if (!handle) almost({ value: box.width, expected: stored.width });
        }
    }
});

test("a side resize holds the opposite edge and centers the vertical crop", () => {
  const base = { width: 1, height: 1 };
  const box = { x: 0.25, y: 0.25, width: 0.5, height: 0.5 };
  const next = dragCrop({ base, box, handle: "w", dx: 0.25, dy: 9 });
  assert.deepEqual(next, { x: 0.5, y: 0.375, width: 0.25, height: 0.25 });
});
