"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { clipClock, trimEdge, restoreFootage, keptDuration } = require("../ui/clip-timing.js");

const timing = {
  takeDuration: 10,
  editedDuration: 5,
  keptRanges: [
    { takeStart: 1, takeEnd: 3, outputStart: 0, outputEnd: 2 },
    { takeStart: 6, takeEnd: 9, outputStart: 2, outputEnd: 5 },
  ],
};
const clock = clipClock({ timing, showRemoved: false });
const clips = clock.clips([0.75, 2, 2, 4, 5, 6, 9, 10]);

test("edited time closes gaps and binds each side of a splice to its own frame", () => {
  assert.equal(clock.length, 5);
  assert.equal(clock.source({ time: 0 }), 1);
  assert.equal(clock.source({ time: 2 }), 6);
  assert.equal(clock.source({ time: 2, ending: true }), 3);
  assert.equal(clock.source({ time: 5 }), 9);
  assert.equal(clock.visible(5), false);
  assert.equal(clock.output(4), 2);
  assert.equal(clock.output(7.5), 3.5);
  assert.equal(clock.left(7.5), "70%");
  assert.equal(clock.style({ start: 2, end: 7 }), "left:20%;width:40%");
  assert.equal(clock.style({ start: 4, end: 5 }), "display:none");
  assert.deepEqual(clips, [
    { start: 1, end: 2 },
    { start: 2, end: 3 },
    { start: 6, end: 9 },
  ]);
  for (let i = 0; i < 5 * 600; i++) {
    const time = i / 600;
    assert.ok(Math.abs(clock.output(clock.source({ time })) - time) < 1e-8);
  }
  const expanded = clipClock({ timing, showRemoved: true });
  assert.equal(expanded.source({ time: 5 }), 5);
  assert.equal(expanded.output(6), 6);
  assert.equal(expanded.left(6), "60%");
  assert.deepEqual(expanded.clips([2]), clips);
});

test("inward trims keep 100ms and outward trims stop at the adjacent source edge", () => {
  const move = (options) => trimEdge({ clips, duration: 10, ...options });
  assert.equal(move({ index: 0, left: true, delta: -20 }).time, 0);
  assert.equal(move({ index: 0, left: false, delta: 1 }).time, 2);
  assert.equal(move({ index: 1, left: false, delta: -7 }).time, 2.1);
  assert.equal(move({ index: 2, left: true, delta: 25 }).time, 8.9);
  assert.equal(move({ index: 2, left: false, delta: 12 }).time, 10);
  assert.deepEqual(move({ index: 2, left: true, delta: -9 }), { start: 3, end: 6, time: 3, restore: true });
  assert.deepEqual(move({ index: 1, left: false, delta: 1.75 }), {
    start: 3,
    end: 4.75,
    time: 4.75,
    restore: true,
  });
  assert.equal(move({ index: 2, left: true, delta: 0.33333 }).time, 6 + 1 / 3);
});

test("restoring part of overlapping cuts preserves original kinds, independent IDs and disabled suggestions", () => {
  const a = { start: 1, end: 7, id: "original", source: "user", kind: "manual", isEnabled: true };
  const b = { start: 3, end: 9, id: "noise", source: "automatic", kind: "silence", isEnabled: true };
  const ignored = { ...b, id: "ignored", isEnabled: false };
  const cuts = [a, b, ignored];
  assert.equal(keptDuration({ cuts, duration: 10 }), 2);
  const next = restoreFootage({ cuts, start: 2, end: 5 });
  assert.deepEqual(next[0], { ...a, end: 2 });
  assert.notEqual(next[1].id, a.id);
  assert.deepEqual(next[1], { ...a, id: next[1].id, start: 5 });
  assert.deepEqual(next[2], { ...b, start: 5 });
  assert.equal(next[3], ignored);
  assert.equal(keptDuration({ cuts: next, duration: 10 }), 5);
  assert.equal(
    keptDuration({ cuts: [...cuts, { start: 0, end: 1 }, { start: 9, end: 10 }], duration: 10 }),
    0,
  );
  assert.deepEqual(restoreFootage({ cuts, start: 0, end: 10 }), [ignored]);
  assert.equal(a.end, 7);
});
