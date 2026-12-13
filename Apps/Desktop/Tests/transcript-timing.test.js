"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {
  timedTranscript,
  transcriptLayout,
  clickRanges,
  mergeSelection,
} = require("../ui/transcript-timing.js");
const { clipClock } = require("../ui/clip-timing.js");

const current = {
  takeDuration: 8,
  editedDuration: 6,
  keptRanges: [
    { takeStart: 0, takeEnd: 2, outputStart: 0, outputEnd: 2 },
    { takeStart: 4, takeEnd: 8, outputStart: 2, outputEnd: 6 },
  ],
};
const transcript = {
  words: [
    { text: "First", startTime: -0.01, endTime: 0.5 },
    { text: "phrase", startTime: 0.55, endTime: 1.55 },
    { text: "Removed", startTime: 2.1, endTime: 2.65 },
    { text: "Beyond", startTime: 4.3, endTime: 5.1 },
    { text: "last", startTime: 7.5, endTime: 9 },
  ],
};
const items = timedTranscript({ transcript, cuts: [], duration: 8 });

test("transcript keeps word timing, bounds to recording and falls back to timed phrases", () => {
  assert.equal(items[0].start, 0);
  assert.equal(items.at(-1).end, 8);
  assert.deepEqual(
    timedTranscript({
      transcript: { segments: [...transcript.words, { text: "", startTime: 1, endTime: 2 }] },
      duration: 8,
      cuts: [],
    }),
    items.map((row) => ({ ...row, kind: "phrase" })),
  );
});

test("only enabled silence outside padded speech can appear as silence", () => {
  const results = timedTranscript({
    transcript: { ...transcript, speechRanges: [{ startTime: 5.65, endTime: 6.25 }] },
    cuts: [
      { start: 1.4, end: 2.2, kind: "silence" },
      { start: 3, end: 4, kind: "manual" },
      { start: 4, end: 4.3, kind: "silence", isEnabled: false },
      { start: 5, end: 7, kind: "silence" },
    ],
    duration: 8,
  });
  assert.deepEqual(
    results
      .filter((item) => item.kind === "silence")
      .map(({ start, end }) => [+start.toFixed(2), +end.toFixed(2)]),
    [
      [1.7, 1.95],
      [5.25, 5.5],
      [6.4, 7],
    ],
  );
});

test("small adjacent words share one drawing while clicks resolve individual source words across cuts", () => {
  const clock = clipClock({ timing: current, showRemoved: false });
  const layout = transcriptLayout({ items, clock });
  assert.equal(layout.hit(0.45), items[0]);
  assert.equal(layout.hit(0.52), null);
  assert.equal(layout.hit(0.62), items[1]);
  assert.equal(layout.hit(2.2), null);
  assert.equal(layout.hit(2.32), items[3]);
  assert.equal(layout.hit(6), null);
  assert.equal(layout.runs.length, 4);
  const runs = layout.visible({ start: 0, end: 2, density: 30 });
  assert.equal(runs.length, 1);
  assert.deepEqual(runs[0].items, items.slice(0, 2));
  assert.equal(layout.visible({ start: 0, end: 2, density: 120 }).length, 2);
  assert.equal(
    transcriptLayout({ items, clock: clipClock({ timing: current, showRemoved: true }) }).hit(2.5),
    items[2],
  );
});

test("shift extends from the original anchor, Ctrl toggles isolated words, gaps stay untouched", () => {
  const click = (options) => clickRanges({ current: null, items, extend: false, toggle: false, ...options });
  const start = click({ target: items[0] });
  const end = click({ current: start, target: items[4], toggle: true });
  assert.deepEqual(end.ranges, [items[0], items[4]]);
  const back = click({ current: end, target: items[2], extend: true });
  assert.deepEqual(back.ranges, items.slice(2));
  assert.equal(back.anchor, items[4]);
  assert.deepEqual(click({ current: back, target: items[3], extend: true }).ranges, items.slice(3));
  assert.deepEqual(click({ current: back, target: items[3], toggle: true }).ranges, [items[2], items[4]]);
  assert.deepEqual(click({ current: end, target: items[3], extend: true, toggle: true }).ranges, [
    items[0],
    items[3],
    items[4],
  ]);
  assert.equal(click({ current: start, target: items[0], toggle: true }), null);
  assert.deepEqual(mergeSelection([items[0], items[1], items[4], { start: 0.75, end: 1.75 }]), [
    { start: 0, end: 0.5 },
    { start: 0.55, end: 1.75 },
    { start: 7.5, end: 8 },
  ]);
});
