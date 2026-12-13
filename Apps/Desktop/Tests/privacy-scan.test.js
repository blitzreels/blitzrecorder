"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { privateAreas } = require("../Tools/ocr/classifier");
const { collectFindings, findingCovered } = require("../ui/privacy-findings");

function inspect(text) {
  const words = text.split(" ").map((word, i) => ({
    text: word,
    flags: i === 0 ? 1 : 0,
    rect: { left: i * 80, top: 15, right: i * 80 + 75, bottom: 35 },
  }));
  return privateAreas({ words, flags: { StartOfLine: 1, EndOfLine: 2 }, width: 1024, height: 200 });
}

test("on-device recognition returns rectangles and categories without the underlying words", () => {
  for (const [text, kind] of [
    ["Email alex@example.com", "email"],
    ["alex @ example.com", "email"],
    ["4242 4242 4242 4242", "card"],
    ["+1 (202) 555-0101", "phone"],
    ["GB82 WEST 1234 5698 7654 32", "iban"],
    ["Password: example only", "secret"],
  ]) {
    const areas = inspect(text);
    assert.deepEqual(
      areas.map((a) => a.kind),
      [kind],
    );
    assert.deepEqual(Object.keys(areas[0]).sort(), ["height", "kind", "width", "x", "y"]);
    assert.ok(areas[0].y < 0.075 && areas[0].height > 0.1);
  }
  for (const safe of [
    "4242 4242 4242 4243",
    "GB82 WEST 1234 5698 7654 31",
    "12:45:16",
    "padding 42 pixels",
  ]) {
    assert.deepEqual(inspect(safe), []);
  }
});

test("repeated samples merge only overlapping boxes and preserve enough time on both sides", () => {
  const area = { kind: "email", x: 0.2, y: 0.2, width: 0.25, height: 0.05 };
  const items = [];
  let active = [];
  for (const [time, areas] of [
    [1, [area]],
    [
      2,
      [
        { ...area, x: 0.23 },
        { ...area, x: 0.6 },
      ],
    ],
    [3, []],
    [4, [area]],
  ]) {
    active = collectFindings({ active, areas, time, interval: 1, duration: 4.7, items });
  }
  assert.deepEqual(
    items.map((item) => [item.start, item.end]),
    [
      [0, 3],
      [1, 3],
      [3, 4.7],
    ],
  );
  assert.ok(Math.abs(items[0].width - 0.28) < 1e-6);
  const covered = { ...items[0], source: "screen" };
  const hidden = (mask) => findingCovered({ masks: [mask], area: items[0], duration: 4.7 });
  assert.equal(hidden(covered), true);
  assert.equal(hidden({ ...covered, source: "camera" }), false);
  assert.equal(hidden({ ...covered, width: 0.25 }), false);
  assert.equal(hidden({ ...covered, end: 2.99 }), false);
});
