"use strict";

const boundCrop = ({ value, low = 0, high = 1 }) => Math.max(low, Math.min(high, value));

function baseCrop({ sourceAspect, frameAspect }) {
  if (!(sourceAspect > 0 && frameAspect > 0)) throw Error("Choose a visible video frame to crop.");
  return { width: Math.min(1, frameAspect / sourceAspect), height: Math.min(1, sourceAspect / frameAspect) };
}

function cropRect({ base, amount, position }) {
  const axis = ({ key, length }) => {
    const extent = base[length] * (1 - boundCrop({ value: amount[key], high: 0.85 }));
    return { [key]: (1 - extent) * boundCrop({ value: (position[key] + 1) / 2 }), [length]: extent };
  };
  return { ...axis({ key: "x", length: "width" }), ...axis({ key: "y", length: "height" }) };
}

function cropControl({ base, box }) {
  const amount = {},
    position = {};
  for (const [key, length] of [
    ["x", "width"],
    ["y", "height"],
  ]) {
    const slack = 1 - box[length];
    amount[key] = boundCrop({ value: 1 - box[length] / base[length], high: 0.85 });
    position[key] = slack > 1e-8 ? boundCrop({ value: (2 * box[key]) / slack - 1, low: -1 }) : 0;
  }
  return { amount, position };
}

function dragCrop({ base, box, handle, dx, dy }) {
  const west = handle.includes("w"),
    east = handle.includes("e");
  const north = handle.includes("n"),
    south = handle.includes("s");
  const dw = (west ? -dx : east ? dx : 0) / box.width,
    dh = (north ? -dy : south ? dy : 0) / box.height;
  const scale = 1 + (Math.abs(dw) >= Math.abs(dh) ? dw : dh);
  const fraction = boundCrop({ value: (scale * box.width) / base.width, low: 0.15 });
  const width = handle ? base.width * fraction : box.width;
  const height = handle ? base.height * fraction : box.height;
  const x = box.x + (handle ? (box.width - width) * (west ? 1 : east ? 0 : 0.5) : dx);
  const y = box.y + (handle ? (box.height - height) * (north ? 1 : south ? 0 : 0.5) : dy);
  return {
    x: boundCrop({ value: x, high: 1 - width }),
    y: boundCrop({ value: y, high: 1 - height }),
    width,
    height,
  };
}

if (typeof module !== "undefined") module.exports = { baseCrop, cropRect, cropControl, dragCrop };
