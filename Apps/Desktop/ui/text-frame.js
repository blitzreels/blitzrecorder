"use strict";

function resizedText({ frame, handle, dx, dy }) {
  if (!Number.isFinite(dx) || !Number.isFinite(dy)) return frame;
  let left = frame.x,
    top = frame.y;
  let right = left + frame.width,
    bottom = top + frame.height;
  if (!handle)
    return {
      ...frame,
      x: Math.min(Math.max(0, 1 - frame.width), Math.max(0, left + dx)),
      y: Math.min(Math.max(0, 1 - frame.height), Math.max(0, top + dy)),
    };
  if (handle.includes("w")) left = Math.min(right - 0.04, Math.max(0, left + dx));
  if (handle.includes("e")) right = Math.max(left + 0.04, Math.min(1, right + dx));
  if (handle.includes("n")) top = Math.min(bottom - 0.025, Math.max(0, top + dy));
  if (handle.includes("s")) bottom = Math.max(top + 0.025, Math.min(1, bottom + dy));
  return { x: left, y: top, width: right - left, height: bottom - top };
}

function captionCoordinates({ x, y, width, height }) {
  return [
    [x, y],
    [width, height],
  ];
}

if (typeof module !== "undefined") module.exports = { resizedText, captionCoordinates };
