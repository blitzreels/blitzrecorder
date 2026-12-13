"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { clipClock } = require("../ui/clip-timing");
const { arrangeItems, itemTiming, movedWords } = require("../ui/placed-timing");

const timing = {
  takeDuration: 8,
  editedDuration: 6,
  keptRanges: [
    { takeStart: 0, takeEnd: 2, outputStart: 0, outputEnd: 2 },
    { takeStart: 4, takeEnd: 8, outputStart: 2, outputEnd: 6 },
  ],
};
const clock = clipClock({ timing, showRemoved: false });

test("overlapping masks get separate reusable rows without changing edit order", () => {
  const masks = [
    { start: 1, end: 3 },
    { start: 0, end: 2 },
    { start: 3, end: 5 },
    { start: 2, end: 4 },
  ];
  assert.deepEqual(arrangeItems(masks), [
    [masks[1], masks[3]],
    [masks[0], masks[2]],
  ]);
  assert.equal(masks[0].start, 1);
});

test("both edges snap to the correct side of removed footage and respect the minimum duration", () => {
  const common = { clock, item: { start: 1, end: 5 }, edges: [2], threshold: 0.1 };
  const move = (options) => itemTiming({ ...common, ...options });
  assert.deepEqual(move({ handle: "start", delta: 0.98 }), { start: 4, end: 5, guide: 2 });
  assert.deepEqual(move({ handle: "end", delta: -0.94 }), { start: 1, end: 2, guide: 2 });
  assert.deepEqual(move({ handle: "move", delta: 0.98 }), { start: 4, end: 6, guide: 2 });
  assert.deepEqual(move({ handle: "move", delta: -0.95 }), { start: 0, end: 2, guide: 2 });
  assert.deepEqual(move({ handle: "move", delta: 8 }), { start: 6, end: 8, guide: undefined });
  assert.equal(move({ handle: "end", delta: -8 }).end, 1.05);
  assert.equal(move({ handle: "start", delta: 8 }).start, 4.95);
  assert.equal(move({ handle: "move", delta: 1.04, threshold: 0 }).guide, undefined);
});

test("word timings follow a cue in edited time and omit words hidden entirely by cuts", () => {
  const cue = {
    start: 1,
    end: 5,
    words: [
      { text: "start", startTime: 0.9, endTime: 1.5, confidence: 0.9 },
      { text: "cut", startTime: 2.1, endTime: 3.9 },
      { text: "end", startTime: 4.2, endTime: 5.1, speakerID: "guest" },
    ],
  };
  assert.deepEqual(movedWords({ cue, clock, timing: { start: 4, end: 6 } }), [
    { text: "start", startTime: 4, endTime: 4.5, confidence: 0.9 },
    { text: "end", startTime: 5.2, endTime: 6, speakerID: "guest" },
  ]);
});
