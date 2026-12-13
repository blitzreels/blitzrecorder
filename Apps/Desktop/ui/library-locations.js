"use strict";

const locationRequest = (args) => engine({ command: "desktopLocations", root: init.outputRoot, ...args });
let dismissedLocations = "";

function showLocationNotice({ suggestions, locations }) {
  const count = suggestions.length;
  const offline = locations.filter((item) => !item.connected);
  const key = [...offline, ...suggestions].map((item) => item.folder).join("\n");
  if (key === dismissedLocations || !key) return;
  const message = offline.length
    ? offline.length === 1
      ? folderName(offline[0].folder) + " is offline"
      : offline.length + " library folders are offline"
    : "Recordings found in " + (count === 1 ? "another folder" : count + " other folders");
  const bar = $("locationNotice");
  bar.hidden = false;
  bar.innerHTML = `${icon("drive")}<strong class="ellipsis grow">${esc(message)}</strong>
    <button class="quiet" id="reviewLocations">Review folders</button>
    ${tool({ id: "dismissLocations", glyph: "close", label: "Dismiss until the folders change" })}`;
  click({ id: "reviewLocations", run: reviewLocations });
  click({
    id: "dismissLocations",
    run: () => {
      dismissedLocations = key;
      bar.hidden = true;
      fitStage();
    },
  });
}

function locationRow({ item, suggested }) {
  const count = item.count === 1 ? "1 recording" : item.count + " recordings";
  const detail = item.connected === false ? "Offline · reconnect this disk" : count;
  const action = suggested ? "Add" : "Remove";
  return `<div class="row location" data-location="${esc(item.folder)}">
    ${icon(item.connected === false ? "drive" : "folder")}
    <div class="column grow"><div class="row"><strong class="ellipsis">${esc(folderName(item.folder))}</strong>
      ${item.primary ? '<span class="saveLocation">New recordings</span>' : ""}</div>
      <small title="${esc(item.folder)}" class="locationPath">${esc(item.folder)}</small>
      <small>${esc(detail)}</small></div>
    ${item.primary ? "" : `<button data-location-action="${suggested ? "include" : "remove"}">${action}</button>`}
  </div>`;
}

async function changeLocation(change) {
  if (busy || recording || speechJob) throw Error("Finish the current recording or transcription first.");
  const response =
    change.action === "add" ? await native({ cmd: "addLibraryFolder" }) : await locationRequest(change);
  if (!response.locations) return;
  dismissedLocations = "";
  if (change.action === "remove") {
    const removed = pathKey(change.folder).replace(/[\\/]+$/, "") + "/";
    const member = (item) => item && pathKey(item.directory).replaceAll("\\", "/").startsWith(removed);
    if (member(lastProject)) lastProject = null;
    if (member(take)) take = null;
    thumbnails.clear();
  }
  if (page() === "library") {
    await showLibrary();
    if (filter.trim()) searchLibrary(filter);
  }
  renderLocations(response);
}

function renderLocations({ locations, suggestions }) {
  modal(`<div class="stack" id="locations">
    <div class="line"><h2>Library folders</h2>${tool({ id: "rescanFolders", glyph: "refresh", label: "Check connected drives" })}</div>
    <p>Browse recordings from several folders together. Removing a folder from Library leaves its files on disk.</p>
    <div class="locationList">
      ${locations.map((item) => locationRow({ item, suggested: false })).join("")}
      ${suggestions.length ? "<h3>Found on this computer</h3>" + suggestions.map((item) => locationRow({ item, suggested: true })).join("") : ""}
    </div>
    <div class="line"><button id="addLibraryFolder">${icon("plus")}Add folder…</button>
      <button data-close class="accent">Done</button></div>
  </div>`);
  click({ id: "rescanFolders", run: reviewLocations });
  click({ id: "addLibraryFolder", run: () => changeLocation({ action: "add" }) });
  all("[data-location-action]").forEach((button) => {
    button.onclick = () => {
      button.disabled = true;
      changeLocation({
        action: button.dataset.locationAction,
        folder: button.closest("[data-location]").dataset.location,
      }).catch(failure);
    };
  });
}

async function reviewLocations() {
  renderLocations(await locationRequest({ action: "review" }));
}
