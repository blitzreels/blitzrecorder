"use strict";

function mergeSelection(ranges) {
  const values = [];
  for (const { start, end } of [...ranges].sort((a, b) => a.start - b.start || a.end - b.end)) {
    if (!Number.isFinite(start + end) || end <= start) continue;
    const tail = values.at(-1);
    if (tail && tail.end + 1e-8 >= start) tail.end = Math.max(tail.end, end);
    else values.push({ start, end });
  }
  return values;
}

function clickRanges({ current, target, items, extend, toggle }) {
  const same = ({ a, b }) => a.start === b.start && a.end === b.end;
  let anchor = target;
  let ranges = [target];
  if (extend && current) {
    anchor = current.anchor;
    const first = items.findIndex((item) => same({ a: item, b: anchor }));
    const last = items.findIndex((item) => same({ a: item, b: target }));
    const segment =
      first >= 0 && last >= 0
        ? items.slice(Math.min(first, last), Math.max(first, last) + 1)
        : items.filter(
            (item) =>
              item.start < Math.max(anchor.end, target.end) &&
              item.end > Math.min(anchor.start, target.start),
          );
    ranges = toggle ? [...current.ranges, ...segment] : segment;
  } else if (toggle && current) {
    const unpicked = current.ranges.filter((item) => !same({ a: item, b: target }));
    ranges = unpicked.length === current.ranges.length ? [...current.ranges, target] : unpicked;
  }
  ranges.sort((a, b) => a.start - b.start || a.end - b.end);
  const unique = ranges.filter((row, i) => i === 0 || !same({ a: row, b: ranges[i - 1] }));
  return unique.length ? { anchor, ranges: unique } : null;
}

function timedTranscript({ transcript, duration, cuts }) {
  if (!transcript) return [];
  const wordLevel = !!transcript.words?.length;
  const source = wordLevel ? transcript.words : transcript.segments || [];
  const words = [];
  source.forEach(({ text, startTime, endTime }, index) => {
    const start = Math.max(0, startTime);
    const end = Math.min(duration, endTime);
    if (text?.trim() && end > start)
      words.push({ start, end, text: text.trim(), kind: wordLevel ? "word" : "phrase", index });
  });
  const pauses = mergeSelection(cuts.filter((c) => c.kind === "silence" && c.isEnabled !== false));
  if (pauses.length) {
    const speech = mergeSelection(
      [
        ...words,
        ...(transcript.speechRanges || []).map(({ startTime, endTime }) => ({
          start: startTime,
          end: endTime,
        })),
      ].map(({ start, end }) => ({ start: start - 0.15, end: end + 0.15 })),
    );
    let head = 0;
    for (const pause of pauses) {
      let cursor = Math.max(0, pause.start);
      const end = Math.min(duration, pause.end);
      const append = (right) => {
        if (right - cursor >= 1 / 600)
          words.push({ start: cursor, end: right, text: "Silence", kind: "silence", index: -1 });
      };
      while (head < speech.length && speech[head].end <= cursor) head++;
      for (let index = head; index < speech.length && speech[index].start < end; index++) {
        append(speech[index].start);
        cursor = Math.max(cursor, speech[index].end);
      }
      append(end);
    }
  }
  return words.sort((a, b) => a.start - b.start || a.end - b.end);
}

function transcriptLayout({ items, clock }) {
  const runs = [];
  let furthest = 0;
  for (const item of items) {
    const left = clock.output(item.start),
      right = clock.output(item.end);
    if (right <= left + 1e-8) continue;
    furthest = Math.max(furthest, right);
    runs.push({ item, left, right, furthest });
  }
  function first(time) {
    let a = 0,
      b = runs.length;
    while (a < b) {
      const m = (a + b) >>> 1;
      if (runs[m].furthest <= time) a = m + 1;
      else b = m;
    }
    return a;
  }
  function hit(time) {
    const run = runs[first(time)];
    return run && run.left <= time ? run.item : null;
  }
  function visible({ start, end, density }) {
    const result = [];
    for (let i = first(start); i < runs.length; i++) {
      const { item, left, right } = runs[i];
      if (left >= end) break;
      if (right <= start) continue;
      const x = left * density;
      const width = (right - left) * density;
      const tail = result.at(-1);
      if (
        tail &&
        item.kind === tail.kind &&
        (tail.width < 24 || width < 24) &&
        x - (tail.x + tail.width) <= 6
      ) {
        tail.width = Math.max(tail.width, x + width - tail.x);
        tail.items.push(item);
      } else result.push({ kind: item.kind, items: [item], x, width });
    }
    return result;
  }
  return { runs, hit, visible };
}

if (typeof module !== "undefined")
  module.exports = { mergeSelection, clickRanges, timedTranscript, transcriptLayout };
