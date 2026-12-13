"use strict";

function arrangeItems(items) {
  const lanes = [];
  for (const item of [...items].sort((a, b) => a.start - b.start)) {
    const row = lanes.find((parts) => parts.at(-1).end <= item.start);
    if (row) row.push(item);
    else lanes.push([item]);
  }
  return lanes;
}

function itemTiming({ item, clock, delta, handle, edges, threshold }) {
  const minimum = Math.min(0.05, clock.length);
  const a = clock.output(item.start);
  const b = clock.output(item.end);
  const start = Math.min(a, clock.length - minimum);
  const end = Math.max(minimum, b);
  function snapped({ value, min, max, other }) {
    const base = Math.min(max, Math.max(min, value));
    let closest = threshold;
    let guide;
    let result = base;
    for (const edge of edges) {
      for (const offset of other ? [0, other] : [0]) {
        const target = edge - offset;
        const distance = Math.abs(base - target);
        if (distance < closest && target >= min - 1e-8 && target <= max + 1e-8) {
          result = Math.min(max, Math.max(min, target));
          guide = edge;
          closest = distance;
        }
      }
    }
    return { result, guide };
  }
  const moving = handle === "move";
  const length = Math.max(minimum, b - a);
  const { result, guide } = moving
    ? snapped({ value: a + delta, min: 0, max: Math.max(0, clock.length - length), other: length })
    : handle === "start"
      ? snapped({ value: a + delta, min: 0, max: end - minimum, other: 0 })
      : snapped({ value: b + delta, min: start + minimum, max: clock.length, other: 0 });
  const from = handle === "end" ? start : result;
  const to = moving ? result + length : handle === "end" ? result : end;
  return { start: clock.source({ time: from }), end: clock.source({ time: to, ending: true }), guide };
}

function movedWords({ cue, timing, clock }) {
  const start = clock.output(timing.start);
  const end = clock.output(timing.end);
  const delta = start - clock.output(cue.start);
  return cue.words.flatMap((word) => {
    const a = clock.output(Math.max(cue.start, word.startTime)) + delta;
    const b = clock.output(Math.min(cue.end, word.endTime)) + delta;
    const left = Math.max(a, start);
    const right = Math.min(b, end);
    if (right <= left + 1e-8) return [];
    return [
      {
        ...word,
        startTime: clock.source({ time: left }),
        endTime: clock.source({ time: right, ending: true }),
      },
    ];
  });
}

if (typeof module !== "undefined") module.exports = { arrangeItems, itemTiming, movedWords };
