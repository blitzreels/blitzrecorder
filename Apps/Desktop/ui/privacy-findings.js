"use strict";

function overlapArea({ a, b }) {
  const x = Math.max(a.x, b.x),
    y = Math.max(a.y, b.y);
  const x2 = Math.min(a.x + a.width, b.x + b.width),
    y2 = Math.min(a.y + a.height, b.y + b.height);
  return Math.max(0, x2 - x) * Math.max(0, y2 - y);
}

function collectFindings({ active, areas, time, interval, duration, items }) {
  const next = [];
  const seen = new Set();
  for (const area of areas) {
    const match = active.find(
      (item) =>
        !seen.has(item) &&
        item.kind === area.kind &&
        overlapArea({ a: item, b: area }) >
          0.5 * Math.min(area.width * area.height, item.width * item.height),
    );
    const end = Math.min(duration, time + interval);
    if (match) {
      const x = Math.min(match.x, area.x),
        y = Math.min(match.y, area.y);
      match.width = Math.max(match.x + match.width, area.x + area.width) - x;
      match.height = Math.max(match.y + match.height, area.y + area.height) - y;
      Object.assign(match, { x, y, end });
      next.push(match);
      seen.add(match);
    } else {
      const item = { ...area, start: Math.max(0, time - interval), end };
      next.push(item);
      items.push(item);
    }
  }
  return next;
}

function findingCovered({ masks, area, duration }) {
  return masks.some(
    (mask) =>
      mask.source === "screen" &&
      (mask.start || 0) <= area.start &&
      (mask.end || duration) >= area.end &&
      overlapArea({ a: mask, b: area }) >= area.width * area.height - 1e-8,
  );
}

if (typeof module !== "undefined") module.exports = { collectFindings, findingCovered };
