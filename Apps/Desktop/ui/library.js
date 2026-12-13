"use strict";

let collection = "All";
let matches = new Set();
let searchTimer;
let searchVersion = 0;
let clipObserver;
function filtered() {
  const lower = filter.toLocaleLowerCase();
  const items = library.filter((item) => {
    if (!inFolder(item) || (!matches.has(item.directory) && !item.title.toLocaleLowerCase().includes(lower)))
      return false;
    switch (collection) {
      case "Recorded":
        return !item.edited && !item.exported;
      case "Edited":
        return item.edited;
      case "Exported":
        return item.exported;
      case "Shared":
        return !!prefs.sharedItems?.[item.directory]?.length;
      default:
        return true;
    }
  });
  if (prefs.sort === "oldest") items.reverse();
  if (prefs.sort === "name") items.sort((a, b) => a.title.localeCompare(b.title));
  return items;
}
function filterResults() {
  listClips();
  const items = filtered();
  if (!items.some((item) => item.directory === take?.directory)) selectRecording(items[0]);
}
function searchLibrary(term) {
  filter = term;
  matches.clear();
  const version = ++searchVersion;
  clearTimeout(searchTimer);
  filterResults();
  if (!term.trim() || !library.some((item) => item.transcriptPath)) return;
  searchTimer = setTimeout(async () => {
    try {
      const result = await engine({ command: "desktopLibrary", root: init.outputRoot, search: term.trim() });
      if (page() !== "library" || version !== searchVersion) return;
      matches = new Set(result.matches);
      filterResults();
    } catch (error) {
      if (version === searchVersion) failure(error);
    }
  }, 180);
}
function displayDate(value) {
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return "";
  return date.toLocaleDateString(undefined, {
    day: "numeric",
    month: "long",
    year: date.getFullYear() === new Date().getFullYear() ? undefined : "numeric",
  });
}
async function importVideo() {
  if (busy || recording) return;
  busy = true;
  const previous = page();
  let selected;
  try {
    await leave();
    if (previous === "library") placeholder({ glyph: "import", title: "Importing video…" });
    const result = await native({ cmd: "importVideo" });
    if (result.takeDir) {
      selected = result.takeDir;
      filter = "";
      collection = "All";
      duration = 0;
      take = { directory: selected };
      await assignFolder(selected);
    }
  } finally {
    busy = false;
    if (selected || previous === "library") await showLibrary();
  }
}
const previewQueue = [];
let previewsRunning = 0;
function loadPreviews() {
  while (previewsRunning < 2 && previewQueue.length) {
    const { directory, track, resolve } = previewQueue.shift();
    ++previewsRunning;
    native({ cmd: "thumbnail", directory, track })
      .catch(() => null)
      .then(resolve)
      .finally(() => {
        --previewsRunning;
        loadPreviews();
      });
  }
}
function mediaPreview({ directory, track }) {
  const key = track ? directory + ":" + track : directory;
  if (!thumbnails.has(key)) {
    const preview = new Promise((resolve) => {
      const task = { directory, track, resolve };
      if (track) previewQueue.unshift(task);
      else previewQueue.push(task);
      loadPreviews();
    });
    thumbnails.set(key, preview);
    if (thumbnails.size > 180) thumbnails.delete(thumbnails.keys().next().value);
    preview.then((result) => {
      if (!result && thumbnails.get(key) === preview) thumbnails.delete(key);
    });
  }
  return thumbnails.get(key);
}
function clipPreview(directory) {
  return mediaPreview({ directory, track: "" });
}
async function showLibrary() {
  if (recording || busy) return;
  const selected = take?.directory || lastProject?.directory;
  await leave();
  const ticket = opening;
  const result = await engine({ command: "desktopLibrary", root: init.outputRoot });
  if (ticket !== opening) return;
  library = result.items;
  setPage("library");
  renderFolders();
  $("toolbar").innerHTML =
    `<h2 class="grow ellipsis">${esc(activeFolder ? components(activeFolder).join(" › ") : "Library")}</h2>
  ${activeFolder && !library.some(inFolder) && !folderIndex.paths.some((path) => path !== activeFolder && inside({ name: path, parent: activeFolder })) ? '<button id="unpinFolder">Remove empty folder</button>' : ""}
  ${segment({
    key: "view",
    value: prefs.view || "list",
    values: [
      { id: "list", icon: "list", label: "List" },
      { id: "grid", icon: "grid", label: "Grid" },
    ],
  })}
    <button id="import">${icon("import")}Import video…</button>${tool({ id: "refresh", glyph: "refresh", label: "Refresh recordings" })}`;
  $("left").innerHTML =
    `<div class="row find"><label class="row grow">${icon("search")}<input type="search" id="search"
    placeholder="Search titles and spoken words" aria-label="Search titles and spoken words" value="${esc(filter)}"></label>
    <div class="sort">${icon("filters")}${picker({
      id: "order",
      label: "Sort recordings",
      value: prefs.sort || "newest",
      values: [
        { id: "newest", label: "Newest first" },
        { id: "oldest", label: "Oldest first" },
        { id: "name", label: "Title" },
      ],
    })}</div></div>
    ${segment({ key: "collection", value: collection, values: ["All", "Recorded", "Edited", "Exported", "Shared"].map((id) => ({ id, label: id })) })}
    <div class="line folderTitle"><button class="quiet" id="foldFolders" aria-expanded="${!prefs.collapseFolders}">${icon(prefs.collapseFolders ? "arrow" : "down")}Folders</button>
    ${tool({ id: "newFolder", glyph: "plus", label: "New folder" })}</div>
    <nav id="folderList" class="column" aria-label="Recording folders" ${prefs.collapseFolders ? "hidden" : ""}></nav>
    <div class="column grow" id="clips"></div>`;
  renderFolders();
  click({ id: "newFolder", run: createFolder });
  click({
    id: "foldFolders",
    run: () => {
      prefs.collapseFolders = !prefs.collapseFolders;
      storePrefs();
      $("folderList").hidden = prefs.collapseFolders;
      $("foldFolders").innerHTML = icon(prefs.collapseFolders ? "arrow" : "down") + "Folders";
      $("foldFolders").setAttribute("aria-expanded", String(!prefs.collapseFolders));
    },
  });
  $("search").oninput = ({ target }) => searchLibrary(target.value);
  $("order").onchange = ({ target }) => {
    prefs.sort = target.value;
    storePrefs();
    listClips();
  };
  all("[data-collection]").forEach(
    (button) =>
      (button.onclick = () => {
        collection = button.dataset.collection;
        all("[data-collection]").forEach((item) => {
          item.classList.toggle("active", item === button);
          item.setAttribute("aria-pressed", String(item === button));
        });
        filterResults();
      }),
  );
  all("[data-view]").forEach(
    (button) =>
      (button.onclick = () => {
        prefs.view = button.dataset.view;
        storePrefs();
        listClips();
      }),
  );
  if ($("unpinFolder")) click({ id: "unpinFolder", run: unpinFolder });
  click({ id: "refresh", run: showLibrary });
  click({ id: "import", run: importVideo });
  listClips();
  await selectRecording(
    filtered().find((item) => pathKey(item.directory) === pathKey(selected)) || filtered()[0],
  );
}
function listClips() {
  const list = $("clips");
  all("[data-view]").forEach((button) =>
    button.classList.toggle("active", button.dataset.view === (prefs.view || "list")),
  );
  list.classList.toggle("grid", prefs.view === "grid");
  list.replaceChildren();
  clipObserver?.disconnect();
  const observer = (clipObserver = new IntersectionObserver(
    (entries) => {
      for (const entry of entries)
        if (entry.isIntersecting) {
          const img = entry.target;
          observer.unobserve(img);
          const directory = img.dataset.path;
          clipPreview(directory).then((result) => {
            if (result) img.src = result.image;
          });
        }
    },
    { root: list },
  ));
  let previous;
  for (const item of filtered()) {
    const day = displayDate(item.created);
    if (day && day !== previous && prefs.sort !== "name") {
      const group = document.createElement("h4");
      group.textContent = day;
      list.append(group);
      previous = day;
    }
    const button = document.createElement("button");
    button.className = "clip";
    button.title = item.title;
    button.dataset.path = item.directory;
    const at = new Date(item.created).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
    button.innerHTML = `<img alt=""><span><strong>${esc(scopedTitle(item))}</strong><small>${esc(at)} · ${esc(item.resolution || describe(item))}</small></span>`;
    button.onclick = () => selectRecording(item);
    button.ondblclick = () => openEditor(item);
    list.append(button);
    const img = button.querySelector("img");
    img.dataset.path = item.directory;
    observer.observe(img);
  }
  highlight();
}
function libraryDetail() {
  const at = new Date(metadata.created).toLocaleString(undefined, {
    day: "numeric",
    month: "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
  $("heading").innerHTML = `<div class="line"><h1 class="ellipsis">${esc(take.title)}</h1>
    <div class="row">${tool({ id: "organize", glyph: "organize", label: "Rename or move to folder" })}
    ${tool({ id: "reveal", glyph: "folder", label: "Show recording folder" })}</div></div>
    <small>${esc(at)} · ${timecode(map.editedDuration)} · ${transcript?.text ? "Transcript" : "No transcript"}</small>
    <div class="row projectActions">
      <button id="edit" class="accent">${icon("edit")}Edit recording</button>
      <button id="libraryExport">${icon("export")}Export</button>
      <button id="libraryShare">${icon("link")}Share</button>
      <button id="libraryAI">${icon("ai")}Copy AI context</button>
    </div>`;
  click({ id: "organize", run: arrangeRecording });
  click({ id: "reveal", run: reveal });
  click({ id: "edit", run: () => openEditor(take) });
  click({ id: "libraryExport", run: exportSheet });
  click({ id: "libraryShare", run: () => shareSheet() });
  click({ id: "libraryAI", run: () => projectPrompt({ copyOnly: true }) });
  $("dock").innerHTML = `<button id="play" aria-label="Play or pause">${icon("play")}</button>
    <small id="clock"></small><input type="range" id="scrub" step=".01" min="0" max="${duration}" value="0" aria-label="Seek">
    <small>${timecode(duration)}</small>${segment({
      key: "libraryspeed",
      value: monitorOptions().speed,
      values: speeds
        .filter((id) => ![0.75, 1.25].includes(id) || id === monitorOptions().speed)
        .map((id) => ({ id, label: id + "×" })),
    })}`;
  all("[data-libraryspeed]").forEach((button) => {
    button.onclick = async () => {
      try {
        await monitorUpdate({ ...monitorOptions(), speed: Number(button.dataset.libraryspeed) });
        all("[data-libraryspeed]").forEach((item) => {
          item.classList.toggle("active", item === button);
          item.setAttribute("aria-pressed", String(item === button));
        });
      } catch (error) {
        failure(error);
      }
    };
  });
  $("scrub").onchange = (event) => seek(Number(event.target.value));
  click({ id: "play", run: togglePlay });
  $("detail").innerHTML =
    segment({
      key: "detail",
      value: detailTab,
      values: ["Transcript", "Files", "Exports", "Notes"].map((label) => ({ id: label, label })),
    }) + '<div id="info" class="column"></div>';
  all("[data-detail]").forEach(
    (button) =>
      (button.onclick = () => {
        detailTab = button.dataset.detail;
        libraryDetail();
      }),
  );
  const info = $("info");
  if (detailTab === "Transcript") showTranscript(info);
  if (detailTab === "Files") {
    info.innerHTML = `<p>${esc(describe(take))} · ${sourceInfo()}</p><div class="row"><button id="rename">Rename…</button>
      <button id="showFiles">Show folder</button></div>`;
    click({ id: "showFiles", run: reveal });
    click({ id: "rename", run: arrangeRecording });
  }
  if (detailTab === "Exports") {
    info.innerHTML =
      metadata.exports
        .map(
          (
            file,
            i,
          ) => `<div class="line"><div class="column grow"><span class="ellipsis">${esc(file.name)}</span>
      <small>${esc(exportDescription(file))} · ${esc(new Date(file.created * 1000).toLocaleString())}</small></div>
      ${file.name.endsWith(".mp4") ? `<button id="shareVariant${i}">${icon("link")}Share</button>` : ""}</div>`,
        )
        .join("") || "<p>No exports yet.</p>";
    if (metadata.exports.length) {
      info.insertAdjacentHTML("beforeend", '<button id="exportsFolder">Show exports in folder</button>');
      click({ id: "exportsFolder", run: reveal });
      metadata.exports.forEach(
        (file, i) =>
          file.name.endsWith(".mp4") &&
          click({ id: "shareVariant" + i, run: () => shareSheet({ file: file.name }) }),
      );
    }
  }
  if (detailTab === "Notes") {
    info.innerHTML = `<textarea id="notes" rows="4" placeholder="Add notes…" aria-label="Notes">${esc(edit.extras.notes)}</textarea>`;
    $("notes").onchange = (event) => change(() => (edit.extras.notes = event.target.value));
  }
  $("viewport").style.setProperty("--canvas", edit.scene.canvasWidth + "/" + edit.scene.canvasHeight);
  updatePosition();
}
