"use strict";

const selectedClips = new Set();
const removedClips = new Map();
let selectionAnchor = "";
let libraryFocus = "";

function resetSelection() {
  selectionAnchor = libraryFocus = "";
  selectedClips.clear();
  $("center").classList.remove("multiple");
}
function selectedRecordings() {
  return filtered().filter((item) =>
    selectedClips.size ? selectedClips.has(item.directory) : item.directory === take?.directory,
  );
}
function removedBatch() {
  return removedClips.get(pathKey(init.outputRoot)) || [];
}
async function showSelection(items) {
  if (busy || page() !== "library" || !items.length) return;
  if (items.length === 1) return selectRecording(items[0]);
  selectedClips.clear();
  for (const item of items) selectedClips.add(item.directory);
  highlight();
  const ticket = opening + 1;
  await leave();
  if (ticket !== opening || page() !== "library") return;
  take = edit = null;
  nav();
  $("center").classList.add("multiple");
  $("heading").innerHTML = `<div class="line bulkHeader"><div><h1>${items.length} projects selected</h1>
    <p>Choose a project below to view its details.</p></div>
    <div class="row"><div class="column"><small>Duration</small><strong id="bulkTime">—</strong></div>
    <div class="column"><small>Size</small><strong id="bulkSize">—</strong></div></div></div>`;
  $("detail").innerHTML = `<div class="bulkProjects">${items
    .map(
      (item) => `<button class="bulkCard column">
    <img alt=""><strong class="ellipsis">${esc(scopedTitle(item))}</strong><small>${esc(displayDate(item.created))}</small></button>`,
    )
    .join("")}</div>`;
  $("dock").innerHTML = `<button id="bulkReveal">${icon("folder")}Show folder</button>
    <button class="danger" id="removeProjects">${icon("trash")}Move ${items.length} projects to Trash…</button>`;
  click({ id: "bulkReveal", run: folder });
  click({ id: "removeProjects", run: confirmRemoval });
  const cards = all(".bulkCard");
  const observer = observeClips();
  for (const img of all(".clip img")) if (!img.src) observer.observe(img);
  cards.forEach((card, index) => {
    card.onclick = () => selectRecording(items[index]);
    const img = card.querySelector("img");
    img.dataset.path = items[index].directory;
    if (index < 8) loadCardImage(img);
    else observer.observe(img);
  });
  const result = await engine({
    command: "desktopLibrary",
    root: init.outputRoot,
    selection: [...selectedClips],
  });
  if (ticket !== opening || !$("bulkTime")) return;
  const metrics = new Map(result.items.map((item) => [pathKey(item.directory), item]));
  let seconds = 0,
    bytes = 0;
  cards.forEach((card, index) => {
    const stat = metrics.get(pathKey(items[index].directory));
    if (!stat) return;
    card.querySelector("small").textContent +=
      ` · ${stat.duration ? timecode(Math.round(stat.duration)) : "—"} · ${fileSize(stat.bytes)}`;
    seconds += stat.duration;
    bytes += stat.bytes;
  });
  if (seconds && result.items.every((item) => item.duration))
    $("bulkTime").textContent = timecode(Math.round(seconds));
  if (bytes) $("bulkSize").textContent = fileSize(bytes);
}

function chooseRecording({ item, event }) {
  if (busy) return;
  const additive = event.ctrlKey || event.metaKey;
  if (!additive && !event.shiftKey) return selectRecording(item);
  const items = filtered();
  const selection = new Set(selectedRecordings().map((recording) => recording.directory));
  libraryFocus = item.directory;
  if (event.shiftKey) {
    const index = items.indexOf(item);
    const anchor = items.findIndex((recording) => recording.directory === selectionAnchor);
    const first = anchor < 0 ? 0 : anchor;
    if (!additive) selection.clear();
    for (let i = Math.min(index, first); i <= Math.max(index, first); i++) selection.add(items[i].directory);
  } else {
    selectionAnchor = item.directory;
    if (selection.has(item.directory)) selection.delete(item.directory);
    else selection.add(item.directory);
  }
  return showSelection(items.filter((recording) => selection.has(recording.directory)));
}

function libraryKey(event) {
  const key = event.key.toLowerCase(),
    mod = event.ctrlKey || event.metaKey;
  if (window.getSelection()?.toString() && !mod) return false;
  const items = filtered();
  if (mod && key === "a" && items.length) {
    selectionAnchor = items[0].directory;
    libraryFocus = items[items.length - 1].directory;
    showSelection(items).catch(failure);
  } else if (mod && key === "z" && !event.shiftKey && removedBatch().length) {
    undoRemoval().catch(failure);
  } else if ((key === "delete" || key === "backspace") && selectedRecordings().length) {
    confirmRemoval();
  } else if (key === "escape" && selectedClips.size) {
    selectRecording(items.find((item) => item.directory === libraryFocus) || selectedRecordings()[0]).catch(
      failure,
    );
  } else if (
    (key === "arrowup" || key === "arrowdown") &&
    items.length &&
    !mod &&
    event.target.type !== "range"
  ) {
    const reference = items.findIndex((item) => item.directory === (libraryFocus || take?.directory));
    const index = Math.max(0, Math.min(items.length - 1, reference + (key === "arrowup" ? -1 : 1)));
    const button = all(".clip")[index];
    button.focus({ preventScroll: true });
    button.scrollIntoView({ block: "nearest" });
    chooseRecording({ item: items[index], event })?.catch(failure);
  } else return false;
  event.preventDefault();
  return true;
}

function confirmRemoval() {
  const items = selectedRecordings();
  if (busy || !items.length) return;
  const label = items.length > 1 ? items.length + " projects" : "“" + esc(items[0].title) + "”";
  modal(`<div class="stack"><h2>Move ${label} to Trash?</h2>
  <p>The original tracks, edits and exports stay on disk in this library’s BlitzRecorder Trash.
  You can restore them later. Shared links stay active.</p>
  <div class="actions"><button data-close>Cancel</button><button id="confirmRemoval" class="danger">Move to Trash</button></div></div>`);
  click({
    id: "confirmRemoval",
    run: () => changeTrash({ action: "trash", items: items.map((item) => item.directory) }),
  });
}

async function changeTrash({ action, items }) {
  if (busy || recording || page() !== "library" || !items.length) return;
  if (speechJob) throw Error("Wait for transcription to finish.");
  const root = init.outputRoot;
  busy = true;
  let result;
  try {
    await saved;
    ++searchVersion;
    clearTimeout(searchTimer);
    $("sheet").close();
    await leave();
    result = await engine({ command: "libraryTrash", action, root, items });
    if (result.items.length) {
      const completed = new Set(result.items.map((item) => item.id));
      if (action === "trash") {
        removedClips.set(pathKey(root), [...completed]);
        if (result.items.some((item) => pathKey(item.directory) === pathKey(lastProject?.directory)))
          lastProject = null;
        take = null;
      } else {
        removedClips.set(
          pathKey(root),
          removedBatch().filter((id) => !completed.has(id)),
        );
        filter = activeFolder = "";
        collection = "All";
        take = { directory: result.items[0].directory };
      }
      matches.clear();
      thumbnails.clear();
    }
  } finally {
    busy = false;
    await showLibrary();
    if (filter.trim()) searchLibrary(filter);
  }
  if (result.errors.length) {
    modal(`<div class="stack"><h2>${result.errors.length === 1 ? "One project needs attention" : result.errors.length + " projects need attention"}</h2>
    <p>${[...new Set(result.errors)].map(esc).join("<br>")}</p><div class="actions"><button data-close>Close</button></div></div>`);
  } else
    notify(
      `${items.length === 1 ? "Project" : items.length + " projects"} ${action === "trash" ? "moved to Trash" : "restored"}.`,
    );
}
function undoRemoval() {
  return changeTrash({ action: "restore", items: removedBatch() });
}
async function openTrash() {
  if (busy) return;
  const root = init.outputRoot;
  const { items } = await engine({ command: "libraryTrash", root, action: "list" });
  if (page() !== "library" || root !== init.outputRoot) return;
  modal(`<div class="stack"><h2>BlitzRecorder Trash</h2>
  ${
    items.length
      ? `<p>Restore a project to its original location in this library.</p>
  <div class="trashList">${items
    .map(
      (item) => `<div class="line">
   <div class="column grow"><strong class="ellipsis">${esc(recordingLabel(item.title))}</strong>
   <small>${esc(new Date(item.date * 1000).toLocaleString())}</small></div>
   <button data-restore="${esc(item.id)}">Restore</button></div>`,
    )
    .join("")}</div>`
      : "<p>Trash is empty.</p>"
  }
  <div class="actions"><button data-close>Done</button></div></div>`);
  all("[data-restore]").forEach(
    (button) =>
      (button.onclick = () =>
        changeTrash({ action: "restore", items: [button.dataset.restore] }).catch(failure)),
  );
}
