"use strict";

let collection = "All";
let matches = new Set();
let searchTimer;
let searchVersion = 0;
let clipObserver;
const normalizeSearch = (text) => text.normalize("NFD").replace(/\p{M}/gu, "").toLocaleLowerCase().trim();
function filtered() {
  const lower = normalizeSearch(filter);
  const items = library.filter((item) => {
    if (
      !inFolder(item) ||
      (!matches.has(item.directory) && !normalizeSearch(recordingLabel(item.title)).includes(lower))
    )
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
  resetSelection();
  listClips();
  const items = filtered();
  if (!items.some((item) => item.directory === take?.directory)) selectRecording(items[0]);
  else if (detailTab === "Transcript" && $("info")) libraryTranscript($("info"));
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
async function importVideo({ batch = false } = {}) {
  if (busy || recording) return;
  busy = true;
  const previous = page();
  let selected;
  try {
    await leave();
    if (previous === "library")
      placeholder({
        glyph: "import",
        title: "Importing videos…",
        detail: "BlitzRecorder syncs cameras that recorded the same sound.",
      });
    const result = await native({ cmd: "importVideo", batch: !!init.smoke && batch });
    if (result.takeDir) {
      selected = result.takeDir;
      filter = "";
      collection = "All";
      duration = 0;
      take = { directory: selected };
      for (const directory of result.directories || [selected]) await assignFolder(directory);
      if (result.directories) {
        const messages = [];
        if (result.synced) messages.push(`Synced ${result.synced} cameras by sound.`);
        const individual = result.directories.length - (result.synced ? 1 : 0);
        if (individual)
          messages.push(`Imported ${individual} ${individual === 1 ? "video" : "videos"} separately.`);
        if (result.separate) messages.push("The cameras could not be aligned.");
        if (result.checkSync) messages.push("Check sync before exporting.");
        if (result.failed)
          messages.push(`Could not import ${result.failed} ${result.failed === 1 ? "file" : "files"}.`);
        notify(messages.join(" "));
      }
    }
    return result;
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
  ++searchVersion;
  clearTimeout(searchTimer);
  await leave();
  const ticket = opening;
  const locations = await locationRequest({ action: "review", brief: true }).catch((error) => {
    notify(error.message);
    return null;
  });
  if (ticket !== opening) return;
  const result = await engine({ command: "desktopLibrary", root: init.outputRoot });
  if (ticket !== opening) return;
  library = result.items;
  setPage("library");
  if (locations) showLocationNotice(locations);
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
    ${removedBatch().length ? `<button id="undoTrash" title="Undo move to Trash (Ctrl+Z)">${icon("undo")}Undo</button>` : ""}
    <button id="import" title="Pick one video or sync several cameras by sound">${icon("import")}Import videos…</button>${tool({ id: "libraryLocations", glyph: "drive", label: "Library folders" })}${tool({ id: "libraryTrash", glyph: "trash", label: "BlitzRecorder Trash" })}${tool({ id: "refresh", glyph: "refresh", label: "Refresh recordings" })}`;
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
  click({ id: "libraryTrash", run: openTrash });
  click({ id: "libraryLocations", run: reviewLocations });
  if ($("undoTrash")) click({ id: "undoTrash", run: undoRemoval });
  click({ id: "import", run: importVideo });
  listClips();
  await selectRecording(
    filtered().find((item) => pathKey(item.directory) === pathKey(selected)) || filtered()[0],
  );
}
function loadCardImage(target) {
  clipPreview(target.dataset.path).then((result) => {
    if (!target.isConnected) return;
    if (result) target.src = result.image;
    else target.dataset.error = "unreadable";
  });
}
function observeClips() {
  clipObserver?.disconnect();
  clipObserver = new IntersectionObserver(
    (entries) => {
      for (const { target, isIntersecting } of entries) {
        if (!isIntersecting) continue;
        clipObserver.unobserve(target);
        loadCardImage(target);
      }
    },
    { rootMargin: "160px" },
  );
  return clipObserver;
}
function listClips() {
  const list = $("clips");
  all("[data-view]").forEach((button) =>
    button.classList.toggle("active", button.dataset.view === (prefs.view || "list")),
  );
  list.classList.toggle("grid", prefs.view === "grid");
  list.replaceChildren();
  const observer = observeClips();
  let eager = 8;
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
    button.title = recordingLabel(item.title);
    button.dataset.path = item.directory;
    const at = new Date(item.created).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit" });
    button.innerHTML = `<img alt=""><span><strong>${esc(scopedTitle(item))}</strong><small>${esc(at)} · ${esc(item.resolution || describe(item))}</small></span>`;
    button.onclick = (event) => chooseRecording({ item, event });
    button.ondblclick = (event) => {
      if (!busy && !event.ctrlKey && !event.metaKey && !event.shiftKey) openEditor(item);
    };
    list.append(button);
    const img = button.querySelector("img");
    img.dataset.path = item.directory;
    if (eager-- > 0) loadCardImage(img);
    else observer.observe(img);
  }
  highlight();
}
function transcriptMoments() {
  const words = transcript?.words || [];
  const query = normalizeSearch(filter);
  if (!query || !words.length) return [];
  let text = "";
  const offsets = [];
  for (const word of words) {
    if (text) text += " ";
    offsets.push(text.length);
    text += normalizeSearch(word.text);
  }
  let index = 0,
    offset = 0;
  const results = [];
  while ((offset = text.indexOf(query, offset)) !== -1) {
    while (index + 1 < offsets.length && offsets[index + 1] <= offset) index++;
    const start = index;
    offset += query.length;
    while (index + 1 < offsets.length && offsets[index + 1] < offset) index++;
    const left = Math.max(0, start - 5),
      right = Math.min(index + 8, words.length);
    const excerpt = words.slice(left, right).map((word, i) => {
      const label = esc(word.text);
      return i + left >= start && i + left <= index ? `<mark>${label}</mark>` : label;
    });
    results.push({
      time: words[start].startTime,
      before: left > 0,
      after: right < words.length,
      excerpt: excerpt.join(" "),
    });
  }
  return results;
}
function libraryTranscript(info) {
  const results = transcriptMoments();
  if (results.length) {
    info.innerHTML = `<div class="line"><strong>${results.length} matching moment${results.length > 1 ? "s" : ""}</strong>
      <button id="wholeTranscript" class="quiet">Show full transcript</button></div>
      <div id="moments" class="column"></div>`;
    const target = $("moments");
    let offset = 0;
    function more() {
      const end = Math.min(offset + 50, results.length);
      for (const item of results.slice(offset, end)) {
        const button = document.createElement("button");
        button.className = "moment quiet";
        button.innerHTML = `<small>${timecode(item.time)}</small><span>${item.before ? "… " : ""}${item.excerpt}${item.after ? " …" : ""}</span>`;
        button.onclick = () => seek(item.time).catch(failure);
        target.append(button);
      }
      offset = end;
      if (end < results.length) {
        const next = document.createElement("button");
        next.textContent = "Show more";
        next.onclick = () => {
          next.remove();
          more();
        };
        target.append(next);
      }
    }
    more();
    click({
      id: "wholeTranscript",
      run: () => {
        $("search").value = "";
        searchLibrary("");
      },
    });
    return;
  }
  if (!transcript?.text && !transcript?.words?.length) {
    const canTranscribe = take.microphonePath || take.systemAudioPath;
    info.innerHTML = `<h3>Transcript</h3><div class="line">
    <div class="column"><strong>No transcript</strong>
    <small>${canTranscribe ? "Generate timed text on this device." : "This recording has no audio track."}</small></div>
    ${canTranscribe ? `<button id="transcribe" ${speechJob ? "disabled" : ""}>${speechJob === take.directory ? "Transcribing…" : "Generate Transcript"}</button>` : ""}</div>`;
    if ($("transcribe")) click({ id: "transcribe", run: transcribe });
    return;
  }
  showTranscript(info);
  info.insertAdjacentHTML(
    "afterbegin",
    `<div class="line"><h3>Transcript</h3><button id="copyTranscript" class="quiet">${icon("copy")}Copy transcript</button></div>`,
  );
  click({
    id: "copyTranscript",
    run: () =>
      copyText({
        text: transcript.text || transcript.words.map((word) => word.text).join(" "),
        label: "Transcript copied",
      }),
  });
}
function fileSize(bytes) {
  if (bytes >= 1e9) return (bytes / 1e9).toFixed(2) + " GB";
  if (bytes >= 1e6) return (bytes / 1e6).toFixed(1) + " MB";
  return Math.max(1, Math.round(bytes / 1000)) + " KB";
}
function revealFile(name) {
  return native({ cmd: "revealInExplorer", path: take.directory, file: name });
}
function originalFiles(info) {
  const files = metadata.sourceFiles || [];
  info.innerHTML = `<div class="line"><h3>Source files</h3><small>${fileSize(files.reduce((total, file) => total + file.bytes, 0))}</small></div>
    <div class="sources">${files
      .map((file, i) => {
        const size = playback.inputs[file.track];
        const glyph =
          file.track === "screen"
            ? "screen"
            : file.track.startsWith("camera")
              ? "camera"
              : file.track === "systemAudio"
                ? "audio"
                : "mic";
        return `<button class="row asset" id="source${i}" title="Show ${esc(file.name)} in folder">
      <span class="assetIcon">${icon(glyph)}</span><span class="column grow"><strong>${esc(file.label)}</strong>
      <small>${esc(file.name)} · ${fileSize(file.bytes)}</small>${size ? `<small>${size.width} × ${size.height} · ${Number(size.fps.toFixed(2))} fps</small>` : ""}</span>${icon("folder")}</button>`;
      })
      .join("")}</div>
    <div class="row"><button id="rename">Rename…</button><button id="showFiles">Show folder</button></div>`;
  files.forEach((file, i) => click({ id: "source" + i, run: () => revealFile(file.name) }));
  click({ id: "showFiles", run: reveal });
  click({ id: "rename", run: arrangeRecording });
}
function libraryDetail() {
  const at = new Date(metadata.created).toLocaleString(undefined, {
    day: "numeric",
    month: "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
  $("heading").innerHTML =
    `<div class="line"><h1 id="recordingTitle" title="Double-click to rename" class="ellipsis">${esc(recordingLabel(take.title))}</h1>
    <div class="row">${tool({ id: "organize", glyph: "organize", label: "Rename or move to folder" })}
    ${tool({ id: "reveal", glyph: "folder", label: "Show recording folder" })}
    ${tool({ id: "removeProject", glyph: "trash", label: "Move to Trash…" })}</div></div>
    <small>${esc(at)} · ${timecode(map.editedDuration)} · ${transcript?.text ? "Transcript" : "No transcript"}</small>
    <div class="row projectActions">
      <button id="edit" class="accent">${icon("edit")}Edit recording</button>
      <button id="libraryExport">${icon("export")}Export</button>
      <button id="libraryShare">${icon("link")}Share</button>
      <button id="libraryAI">${icon("ai")}Copy AI context</button>
    </div>`;
  $("recordingTitle").ondblclick = arrangeRecording;
  click({ id: "organize", run: arrangeRecording });
  click({ id: "reveal", run: reveal });
  click({ id: "removeProject", run: confirmRemoval });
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
  if (detailTab === "Transcript") libraryTranscript(info);
  if (detailTab === "Files") originalFiles(info);
  if (detailTab === "Exports") {
    info.innerHTML =
      metadata.exports
        .map(
          (
            file,
            i,
          ) => `<div class="line"><div class="column grow"><span class="ellipsis">${esc(file.name)}</span>
      <small>${esc(exportDescription(file))} · ${esc(new Date(file.created * 1000).toLocaleString())}</small></div>
      ${tool({ id: "locateExport" + i, glyph: "folder", label: "Show " + esc(file.name) + " in folder" })}
      ${file.name.endsWith(".mp4") ? `<button id="shareVariant${i}">${icon("link")}Share</button>` : ""}</div>`,
        )
        .join("") || "<p>No exports yet.</p>";
    if (metadata.exports.length) {
      info.insertAdjacentHTML("beforeend", '<button id="exportsFolder">Show exports in folder</button>');
      click({ id: "exportsFolder", run: reveal });
      metadata.exports.forEach((file, i) =>
        click({ id: "locateExport" + i, run: () => revealFile(file.name) }),
      );
      metadata.exports.forEach(
        (file, i) =>
          file.name.endsWith(".mp4") &&
          click({ id: "shareVariant" + i, run: () => shareSheet({ file: file.name }) }),
      );
    }
  }
  if (detailTab === "Notes") {
    info.innerHTML = `<div class="line"><h3>Call notes</h3>${metadata.hasLiveNotes ? '<button id="reviewNotes">Open call notes</button>' : "<small>No call notes or marked moments for this recording.</small>"}</div>
      ${metadata.hasLiveNotes ? '<div id="libraryCall"></div>' : ""}
      <h3>My notes</h3><textarea id="notes" rows="4" placeholder="Add notes…" aria-label="Notes">${esc(edit.extras.notes)}</textarea>`;
    if (metadata.hasLiveNotes) {
      mountCallNotes({ call: callState(take.directory), target: $("libraryCall"), tab: "Notes" });
      click({ id: "reviewNotes", run: openCallNotes });
    }
    $("notes").onchange = (event) => change(() => (edit.extras.notes = event.target.value));
  }
  $("viewport").style.setProperty("--canvas", edit.scene.canvasWidth + "/" + edit.scene.canvasHeight);
  updatePosition();
}
