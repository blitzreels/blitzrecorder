"use strict";

const divider = " - ";
const lesson = /^[SM]\d+[EL]\d+$/i;
const folderKey = (name) => name.toLowerCase();
const components = (name) => name.split(divider).map((part) => part.trim());
const inside = ({ name, parent }) =>
  !parent || folderKey(name) === folderKey(parent) || folderKey(name).startsWith(folderKey(parent + divider));

function foldersFor({ items, pins }) {
  const known = new Map(),
    counts = new Map(),
    parsed = new Map();
  function include(parts) {
    for (let n = 1; n <= parts.length; n++) {
      const path = parts.slice(0, n).join(divider);
      if (path) known.set(folderKey(path), path);
    }
  }
  for (const name of pins) include(components(name));
  for (const item of items) {
    const parts = components(item.title);
    const code = parts.findIndex((part, i) => i > 0 && i < parts.length - 1 && lesson.test(part));
    if (code > 0) {
      include(parts.slice(0, code));
      continue;
    }
    for (let n = 1; n < parts.length; n++) {
      const prefix = parts.slice(0, n);
      if (!prefix.every(Boolean)) break;
      const key = folderKey(prefix.join(divider));
      counts.set(key, (counts.get(key) || 0) + 1);
      if (counts.get(key) > 1) include(prefix);
    }
  }
  for (const item of items) {
    const parts = components(item.title);
    let result = { folder: "", title: item.title };
    for (let n = parts.length - 1; n > 0; n--) {
      const path = known.get(folderKey(parts.slice(0, n).join(divider)));
      if (!path) continue;
      result = { folder: path, title: parts.slice(n).join(divider) };
      if (lesson.test(parts[n])) break;
    }
    parsed.set(item.directory, result);
  }
  return {
    paths: Array.from(known.values()).sort((a, b) =>
      a.localeCompare(b, undefined, { numeric: true, sensitivity: "base" }),
    ),
    parsed,
  };
}

let activeFolder = "",
  folderIndex = { paths: [], parsed: new Map() };
const folderPins = () => prefs.folderPins?.[init.outputRoot] || [];
function setFolderPins(names) {
  prefs.folderPins ??= {};
  prefs.folderPins[init.outputRoot] = names;
  storePrefs();
}
function folderItem(item) {
  return folderIndex.parsed.get(item.directory) || { folder: "", title: item.title };
}
function inFolder(item) {
  return inside({ name: folderItem(item).folder, parent: activeFolder });
}
function recordingLabel(title) {
  const match = title?.match(
    /^(.*?)(?:take-)?(\d{4}-\d{2}-\d{2})[T-](\d{2})-(\d{2})-(\d{2})(Z?)(?:-[a-f\d]{8}| \(\d+\))?$/i,
  );
  if (!match || (match[1] && !match[1].endsWith(divider))) return title;
  const when = new Date(`${match[2]}T${match[3]}:${match[4]}:${match[5]}${match[6]}`);
  if (!Number.isFinite(when.getTime())) return title;
  return (
    match[1] + "Recording at " + when.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })
  );
}
function scopedTitle(item) {
  return recordingLabel(activeFolder ? folderItem(item).title : item.title);
}
async function browseFolder(name) {
  if (busy || recording) return;
  activeFolder = name;
  filter = "";
  collection = "All";
  await showLibrary();
}
function renderFolders() {
  const stack = $("folderList");
  stack?.replaceChildren();
  folderIndex = foldersFor({ items: library, pins: folderPins() });
  if (!folderIndex.paths.includes(activeFolder)) activeFolder = "";
  if (!stack) return;
  for (const name of folderIndex.paths) {
    const parts = components(name),
      selected = page() === "library" && activeFolder === name;
    const count = library.filter((item) => inside({ name: folderItem(item).folder, parent: name })).length;
    const row = document.createElement("button");
    row.className = "navrow" + (selected ? " active" : "");
    row.style.paddingLeft = 8 + Math.min(3, parts.length - 1) * 11 + "px";
    row.title = parts.join(" › ");
    row.innerHTML = icon("folder") + `<span class="grow">${esc(parts.at(-1))}</span><small>${count}</small>`;
    row.onclick = () => browseFolder(name);
    stack.append(row);
  }
  $("recordings").classList.toggle("active", page() === "library");
}
function folderPicker({ id, value }) {
  return picker({
    id,
    label: "Folder",
    value,
    values: [
      { id: "", label: "Recordings" },
      ...folderIndex.paths.map((name) => ({ id: name, label: components(name).join(" › ") })),
    ],
  });
}
function createFolder() {
  modal(`<form id="createFolder"><div class="stack"><h2>New folder</h2>
    <label class="column">Inside ${folderPicker({ id: "parentFolder", value: activeFolder })}</label>
    <label class="column">Name<input required id="folderName" autocomplete="off" maxlength="100" placeholder="Folder name"></label>
    <p id="folderError" role="alert" hidden></p>
  </div><div class="actions"><button type="button" data-close>Cancel</button><button class="accent" type="submit">Create</button></div></form>`);
  $("folderName").focus();
  $("createFolder").onsubmit = async (event) => {
    event.preventDefault();
    const name = $("folderName").value.trim();
    const full = [$("parentFolder").value, name].filter(Boolean).join(divider);
    const duplicate = folderIndex.paths.some((path) => folderKey(path) === folderKey(full));
    if (!name || name.includes(divider) || /[\/:\\]/.test(name) || lesson.test(name) || duplicate) {
      $("folderError").hidden = false;
      $("folderError").textContent = duplicate
        ? "This folder already exists."
        : "Choose a name without slashes, colons, lesson codes or a spaced dash.";
      return;
    }
    setFolderPins([...folderPins(), full]);
    $("sheet").close();
    await browseFolder(full);
  };
}
async function unpinFolder() {
  if (!activeFolder || library.some(inFolder)) return;
  setFolderPins(folderPins().filter((path) => !inside({ name: path, parent: activeFolder })));
  await browseFolder("");
}
function arrangeRecording() {
  if (!take || busy) return;
  const item = folderItem(take),
    current = take.directory;
  modal(`<form id="arrange"><div class="stack"><h2>Organize recording</h2>
    <label class="column">Name<input required id="name" autocomplete="off" maxlength="256" value="${esc(recordingLabel(item.title))}"></label>
    <label class="column">Folder${folderPicker({ id: "destinationFolder", value: item.folder })}</label>
  </div><div class="actions"><button type="button" data-close>Cancel</button>
    <button class="accent" id="renameNow" type="submit">Save</button></div></form>`);
  $("arrange").onsubmit = async (event) => {
    event.preventDefault();
    const name = $("name").value.trim(),
      destination = $("destinationFolder").value;
    if (!name || busy) return;
    const title = [destination, name].filter(Boolean).join(divider);
    $("renameNow").disabled = true;
    try {
      await saved;
      await native({ cmd: "rename", directory: current, title });
      if (lastProject?.directory === current) lastProject.title = title;
      if (destination && !folderPins().includes(destination)) setFolderPins([...folderPins(), destination]);
      $("sheet").close();
      await browseFolder(destination);
    } catch (error) {
      failure(error);
    }
  };
  $("name").focus();
  $("name").select();
}
async function assignFolder(directory) {
  if (!activeFolder) return;
  const item = await engine({ command: "openTake", directory });
  const title = activeFolder + divider + item.take.title;
  await native({ cmd: "rename", directory, title });
}
