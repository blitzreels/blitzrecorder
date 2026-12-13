"use strict";

function clipClock({ timing, showRemoved }) {
  const ranges = timing.keptRanges;
  const length = showRemoved ? timing.takeDuration : timing.editedDuration;
  function first(test) {
    let low = 0,
      high = ranges.length;
    while (low < high) {
      const index = (low + high) >>> 1;
      if (test(ranges[index])) high = index;
      else low = index + 1;
    }
    return ranges[low];
  }
  function output(time) {
    if (showRemoved) return Math.max(0, Math.min(time, length));
    const part = first((range) => range.takeEnd > time);
    return part ? part.outputStart + Math.max(0, time - part.takeStart) : length;
  }
  function source({ time, ending = false }) {
    if (showRemoved) return Math.max(0, Math.min(time, length));
    const part = first((range) => (ending ? range.outputEnd >= time - 1e-8 : range.outputEnd > time + 1e-8));
    return part
      ? Math.min(part.takeEnd, part.takeStart + Math.max(0, time - part.outputStart))
      : (ranges.at(-1)?.takeEnd ?? 0);
  }
  function percent(time) {
    return (100 * time) / Math.max(length, 1e-6) + "%";
  }
  function style({ start, end }) {
    const left = output(start),
      right = output(end);
    return right > left ? `left:${percent(left)};width:${percent(right - left)}` : "display:none";
  }
  function clips(splits) {
    const parts = [];
    let index = 0;
    for (const range of ranges) {
      let start = range.takeStart;
      while (index < splits.length && splits[index] < range.takeEnd) {
        const end = splits[index++];
        if (end > start + 1e-6 && range.takeEnd > end + 1e-6) {
          parts.push({ start, end });
          start = end;
        }
      }
      parts.push({ start, end: range.takeEnd });
    }
    return parts;
  }
  return {
    length,
    output,
    source,
    percent,
    style,
    clips,
    showRemoved,
    left: (time) => percent(output(time)),
    visible: (time) =>
      showRemoved ||
      time === ranges.at(-1)?.takeEnd ||
      (first((range) => range.takeEnd > time)?.takeStart ?? Infinity) <= time,
  };
}

function trimEdge({ clips, index, left, delta, duration }) {
  const clip = clips[index];
  const anchor = left ? clip.start : clip.end;
  const lower = left ? (clips[index - 1]?.end ?? 0) : Math.min(clip.end, clip.start + 0.1);
  const upper = left ? Math.max(clip.start, clip.end - 0.1) : (clips[index + 1]?.start ?? duration);
  const time = Math.max(lower, Math.min(upper, Math.round((anchor + delta) * 600) / 600));
  return {
    start: Math.min(anchor, time),
    end: Math.max(anchor, time),
    time,
    restore: left ? time < anchor : time > anchor,
  };
}

function restoreFootage({ cuts, start, end }) {
  if (end <= start) return cuts;
  return cuts.flatMap((cut) => {
    if (cut.isEnabled === false || cut.end <= start || cut.start >= end) return [cut];
    const parts = [];
    if (start - cut.start >= 1 / 600) parts.push({ ...cut, end: start });
    if (cut.end - end >= 1 / 600)
      parts.push({ ...cut, id: parts.length ? crypto.randomUUID() : cut.id, start: end });
    return parts;
  });
}

function keptDuration({ cuts, duration }) {
  let left = duration,
    at = 0;
  for (const cut of cuts.filter((cut) => cut.isEnabled !== false).sort((a, b) => a.start - b.start)) {
    const end = Math.min(duration, cut.end);
    left -= Math.max(0, end - Math.max(at, cut.start));
    at = Math.max(at, end);
  }
  return left;
}

if (typeof module !== "undefined") module.exports = { clipClock, restoreFootage, trimEdge, keptDuration };
