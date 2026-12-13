"use strict";

const textCanvas = $("textCanvas");
let textDraft = null,
  cancelTextDrag;

function titlePreview(item) {
  if (item.id === currentTitle && $("titleText") === document.activeElement && $("titleText")?.value.trim())
    item = { ...item, text: $("titleText").value.trim() };
  if (item.id && textDraft?.kind === "text" && textDraft.id === item.id)
    return { ...item, frame: textDraft.frame };
  return item;
}

function captionPreview() {
  if (textDraft?.kind !== "caption") return edit.captions;
  return { ...edit.captions, frame: captionCoordinates(textDraft.frame) };
}

function activeTextFrames() {
  const frames = edit.extras.textOverlays
    .filter((item) => item.text?.trim() && position >= item.start && position < item.end)
    .map((item) => ({ kind: "text", item, frame: item.frame }));
  const cue = edit.captions.isEnabled && captionAt(position);
  if (cue && !$("caption").hidden) {
    const item = edit.captions.cues.find((c) => c.id.toLowerCase() === cue.id.toLowerCase());
    if (item) frames.push({ kind: "caption", item, frame: JSON.parse($("caption").dataset.bounds) });
  }
  return frames;
}

function highlightTextFrames() {
  for (const node of textCanvas.children)
    node.classList.toggle(
      "chosen",
      placedChoice?.kind === node.dataset.kind && placedChoice.id === node.dataset.id,
    );
}

function updateTextCanvas() {
  const hidden =
    !edit ||
    !playback ||
    page() !== "editor" ||
    playing ||
    recording ||
    tab === "privacy" ||
    $("frame").hidden;
  textCanvas.hidden = hidden;
  if (hidden) {
    cancelTextDrag?.();
    textCanvas.replaceChildren();
    return;
  }
  if (cancelTextDrag) return;
  const frames = activeTextFrames();
  while (textCanvas.children.length > frames.length) textCanvas.lastChild.remove();
  for (const [index, { kind, item, frame }] of frames.entries()) {
    let node = textCanvas.children[index];
    if (!node) {
      node = document.createElement("div");
      node.tabIndex = 0;
      node.setAttribute("role", "group");
      node.innerHTML = handles.map((handle) => `<i data-grip="${handle}"></i>`).join("");
      node.onpointerdown = dragTextFrame;
      node.onkeydown = nudgeTextFrame;
      textCanvas.append(node);
    }
    node.dataset.kind = kind;
    node.dataset.id = item.id;
    node.setAttribute(
      "aria-label",
      `Position ${item.text}. Drag or use arrow keys to move. Drag handles to resize.`,
    );
    node.title = kind === "caption" ? "Move or resize all captions" : "Move or resize this title";
    paintLayer({ node, box: frame, pad: 0 });
  }
  highlightTextFrames();
}

function textTarget(node) {
  return activeTextFrames().find((row) => row.kind === node.dataset.kind && row.item.id === node.dataset.id);
}

function focusTextFrame({ item, kind }) {
  choosePlaced({ item, kind });
  if (!focusMode || tab === "text") openTextPane(kind === "caption" ? "captions" : "text");
}

function commitTextFrame({ target, frame }) {
  const { kind, item } = target;
  if (!placedCollection(kind).includes(item)) return;
  change(() => {
    if (kind === "caption") edit.captions.frame = captionCoordinates(frame);
    else item.frame = frame;
  });
  if (tab === "text") inspector();
}

function dragTextFrame(event) {
  if (event.button !== 0 || !event.isPrimary || cancelTextDrag || busy || playing) return;
  const node = event.currentTarget;
  const target = textTarget(node);
  if (!target) return;
  event.preventDefault();
  const origin = opening;
  const projectEdit = edit;
  const handle = event.target.dataset.grip || "";
  const rect = textCanvas.getBoundingClientRect();
  const pointer = event.pointerId;
  if (event.isTrusted) node.setPointerCapture(pointer);
  node.classList.add("dragging");
  function finish() {
    cancelTextDrag = null;
    node.onpointermove = node.onlostpointercapture = node.onpointercancel = node.onpointerup = null;
    if (node.hasPointerCapture(pointer)) node.releasePointerCapture(pointer);
    textDraft = null;
    node.classList.remove("dragging");
  }
  function preview(e) {
    if (e.pointerId !== pointer) return;
    const dx = e.clientX - event.clientX,
      dy = e.clientY - event.clientY;
    if (!textDraft && Math.hypot(dx, dy) < 2) return;
    const frame = resizedText({ handle, frame: target.frame, dx: dx / rect.width, dy: dy / rect.height });
    textDraft = { id: target.item.id, kind: target.kind, frame };
    paintLayer({ node, box: frame, pad: 0 });
    if (target.kind === "caption") updateCaption();
    else updateTitles();
  }
  cancelTextDrag =
    node.onlostpointercapture =
    node.onpointercancel =
      () => {
        finish();
        if (edit === projectEdit && origin === opening && page() === "editor") {
          updateTitles();
          updateCaption();
          updateTextCanvas();
        }
      };
  node.onpointermove = preview;
  node.onpointerup = (e) => {
    if (e.pointerId !== pointer) return;
    preview(e);
    const frame = textDraft?.frame;
    finish();
    if (edit !== projectEdit || origin !== opening) return;
    if (frame) commitTextFrame({ target, frame });
    else updateTextCanvas();
  };
  focusTextFrame(target);
  node.focus({ preventScroll: true });
}

function nudgeTextFrame(event) {
  if (cancelTextDrag || busy || playing || textCanvas.hidden) return;
  const move = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowDown: [0, 1], ArrowUp: [0, -1] }[event.key];
  const target = textTarget(event.currentTarget);
  if (!target || (!move && ![" ", "Enter"].includes(event.key))) return;
  event.preventDefault();
  event.stopPropagation();
  focusTextFrame(target);
  if (!move) return;
  const amount = event.shiftKey ? 10 : 1;
  const frame = resizedText({
    frame: target.frame,
    handle: "",
    dx: (move[0] * amount) / edit.scene.canvasWidth,
    dy: (move[1] * amount) / edit.scene.canvasHeight,
  });
  commitTextFrame({ target, frame });
}
