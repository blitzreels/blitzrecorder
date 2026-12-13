"use strict";

function maskBox({ mask, layer }) {
  const { frame, uv } = layer;
  const left = Math.max(mask.x, uv.x);
  const top = Math.max(mask.y, uv.y);
  const right = Math.min(mask.x + mask.width, uv.x + uv.width);
  const bottom = Math.min(mask.y + mask.height, uv.y + uv.height);
  if (!(right > left && bottom > top)) return null;
  return {
    x: frame.x + ((left - uv.x) * frame.width) / uv.width,
    y: frame.y + ((top - uv.y) * frame.height) / uv.height,
    width: ((right - left) * frame.width) / uv.width,
    height: ((bottom - top) * frame.height) / uv.height,
  };
}

function maskPoint({ point, layer }) {
  const { frame, uv } = layer;
  const x = (point.x - frame.x) / frame.width;
  const y = (point.y - frame.y) / frame.height;
  const inside = x >= 0 && x <= 1 && y >= 0 && y <= 1;
  return {
    x: uv.x + Math.min(1, Math.max(0, x)) * uv.width,
    y: uv.y + Math.min(1, Math.max(0, y)) * uv.height,
    inside: inside && (!layer.circle || (x - 0.5) ** 2 + (y - 0.5) ** 2 <= 0.25),
  };
}

function maskGesture({ first, point, original, handle }) {
  if (!original) {
    return {
      x: Math.min(first.x, point.x),
      y: Math.min(first.y, point.y),
      width: Math.abs(point.x - first.x),
      height: Math.abs(point.y - first.y),
    };
  }
  const { x, y, width, height } = original;
  const dx = point.x - first.x,
    dy = point.y - first.y;
  if (!handle)
    return {
      x: Math.max(0, Math.min(1 - width, x + dx)),
      y: Math.max(0, Math.min(1 - height, y + dy)),
      width,
      height,
    };
  const left = handle.includes("w") ? Math.max(0, Math.min(x + width - 0.005, x + dx)) : x;
  const top = handle.includes("n") ? Math.max(0, Math.min(y + height - 0.005, y + dy)) : y;
  const right = handle.includes("e") ? Math.min(1, Math.max(x + 0.005, x + width + dx)) : x + width;
  const bottom = handle.includes("s") ? Math.min(1, Math.max(y + 0.005, y + height + dy)) : y + height;
  return { x: left, y: top, width: right - left, height: bottom - top };
}

function maskTime({ clock, playhead, selection }) {
  if (selection) return selection;
  const start = Math.min(clock.output(playhead), Math.max(0, clock.length - 30));
  return {
    start: clock.source({ time: start }),
    end: clock.source({ time: Math.min(start + 30, clock.length), ending: true }),
  };
}

if (typeof module !== "undefined") module.exports = { maskBox, maskPoint, maskGesture, maskTime };
