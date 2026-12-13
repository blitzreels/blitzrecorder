"use strict";

const hosting = (request) => engine({ command: "hosting", ...request });
async function copyText({ text, label }) {
  await native({ cmd: "copyText", text });
  notify(label);
}
function connectToHosting({ next, email = "", exporting = false }) {
  const challenge = !!email;
  const form = `<form id="connect"><div class="stack">
    <h2>${challenge ? "Check your email" : "Share with BlitzRecorder"}</h2>
    <p>${challenge ? "Enter the code sent to " + esc(email) + "." : "Sign in to create and manage watch links. Recordings stay on your computer until you choose to upload an export."}</p>
    <label class="column">${challenge ? "Sign-in code" : "Email"}
    <input required id="credential" type="${challenge ? "text" : "email"}" autocomplete="${challenge ? "one-time-code" : "email"}"
    ${challenge ? 'inputmode="numeric"' : ""} maxlength="${challenge ? 12 : 254}"></label>
    <p id="accountError" role="alert" hidden></p>
  </div><div class="actions">
    ${exporting ? "" : '<button type="button" data-close>Cancel</button>'}
    <button class="accent" type="submit" id="connectSubmit">${challenge ? "Sign in" : "Send code"}</button>
  </div></form>`;
  if (exporting) linkOutputsPanel(form);
  else modal(form);
  $("credential").focus();
  $("connect").onsubmit = async (event) => {
    event.preventDefault();
    const input = $("credential").value.trim();
    const submit = $("connectSubmit");
    if (!input || submit.disabled) return;
    submit.disabled = true;
    try {
      if (challenge) {
        const session = await hosting({ action: "verify", code: input });
        if (!submit.isConnected || !$("sheet").open) return;
        $("sheet").close();
        await next(session);
      } else {
        const sent = await hosting({ action: "requestCode", email: input });
        if (submit.isConnected && $("sheet").open) connectToHosting({ next, email: sent.email, exporting });
      }
    } catch (error) {
      if (!submit.isConnected || !$("sheet").open) return failure(error);
      $("accountError").hidden = false;
      $("accountError").textContent = error.message;
    } finally {
      submit.disabled = false;
    }
  };
}
function shareWelcome({ container, recording }) {
  const example = recording || library[0];
  const title = example?.title || "Your recording";
  container.innerHTML = `<div class="emptyLibrary welcome">
    <div class="shareExample" aria-hidden="true">
      <div class="sampleVideo"><img alt="" id="welcomeThumbnail" hidden>
      <span class="samplePlay">${icon("play")}</span>
      <div class="row"><strong class="ellipsis grow">${esc(title)}</strong>
      ${recording && duration ? timecode(duration) : ""}</div></div>
      <div class="sampleLink row">${icon("link")}<span>blitzrecorder.com/s/<b>k3f9x2</b></span>${icon("check")} Copied</div>
    </div>
    <h1>Send a recording as a link</h1>
    <p>Viewers press play in any browser. No download, no account.</p>
    <form class="row" id="startSharing">${icon("mail")}
      <input id="hostingEmail" aria-label="Email" type="email" placeholder="you@example.com" maxlength="254" required autocomplete="email">
      <button id="signIn" class="icon" title="Send code" aria-label="Send code">${icon("next")}</button>
    </form>
    <small id="emailStatus" role="status">We’ll email you a sign-in code. No password needed.</small>
    <small>Videos stay on this device until you choose to upload an export.</small>
  </div>`;
  const image = $("welcomeThumbnail");
  if (example)
    clipPreview(example.directory).then((item) => {
      if (!item?.image || !image.isConnected) return;
      image.src = item.image;
      image.hidden = false;
    });
  const button = $("signIn");
  const field = $("hostingEmail");
  const status = $("emailStatus");
  button.disabled = true;
  field.oninput = () => (button.disabled = !field.validity.valid);
  $("startSharing").onsubmit = async (event) => {
    event.preventDefault();
    if (button.disabled || !field.validity.valid) return;
    button.disabled = field.disabled = true;
    status.textContent = "Sending sign-in code…";
    try {
      const sent = await hosting({ action: "requestCode", email: field.value.trim() });
      if (!field.isConnected) return;
      status.textContent = "Check your email for the code.";
      connectToHosting({ next: showShared, email: sent.email });
    } catch (error) {
      status.textContent = error.message;
    } finally {
      button.disabled = field.disabled = false;
    }
  };
}
async function showShared() {
  if (busy || recording) return;
  const selected = playback ? take : null;
  await leave();
  const ticket = opening;
  playback = null;
  setPage("shared");
  $("toolbar").innerHTML =
    `<h2 class="grow">Shared</h2><button id="import" title="Pick one video or sync several cameras by sound">${icon("import")}Import videos…</button>${tool({ id: "reloadShared", glyph: "refresh", label: "Refresh shared videos" })}`;
  click({ id: "reloadShared", run: showShared });
  click({ id: "import", run: importVideo });
  const container = $("sharedLibrary");
  container.innerHTML = '<div class="emptyLibrary"><p>Checking your account…</p></div>';
  const account = await hosting({ action: "session" });
  if (ticket !== opening) return;
  if (!account.signedIn) {
    $("reloadShared").hidden = true;
    shareWelcome({ container, recording: selected });
    return;
  }
  $("toolbar").insertAdjacentHTML(
    "beforeend",
    `<small class="ellipsis">${esc(account.email)}</small><button id="signOut">Sign out</button>`,
  );
  click({
    id: "signOut",
    run: async () => {
      try {
        await hosting({ action: "disconnect" });
      } finally {
        await showShared();
      }
    },
  });
  try {
    const { videos } = await hosting({ action: "list" });
    if (ticket !== opening) return;
    container.innerHTML = videos.length
      ? '<div class="sharedRows"></div>'
      : `<div class="emptyLibrary">${icon("link")}<h2>No shared videos yet</h2>
      <p>Open a recording in the editor and select Share to create your first watch link.</p>
      <button id="browseVideos">Browse recordings</button></div>`;
    if ($("browseVideos")) click({ id: "browseVideos", run: () => browseFolder("") });
    for (const video of videos) {
      const row = document.createElement("section");
      row.className = "sharedVideo row";
      const listed = video.listed !== false;
      const ready = video.status === "ready" && video.url;
      const status = ready
        ? listed
          ? "Shared"
          : "Unlisted"
        : {
            uploading: "Upload incomplete",
            processing: "Processing",
            queued: "Processing",
            failed: "Processing failed",
          }[video.status] || "Pending";
      row.innerHTML = `${icon("link")}<div class="grow column"><strong class="ellipsis">${esc(video.title)}</strong>
        <small>${status} · ${timecode(video.duration)}${video.error ? " · " + esc(video.error) : ""}</small></div>
        ${ready && listed ? "<button data-copy>Copy link</button>" : ""}
        ${ready ? "<button data-listed>" + (listed ? "Unlist" : "List") + "</button>" : ""}
        <button data-remove class="icon" title="Remove shared video" aria-label="Remove shared video">${icon("trash")}</button>`;
      const copy = row.querySelector("[data-copy]"),
        toggle = row.querySelector("[data-listed]");
      if (copy)
        copy.onclick = async () => {
          await copyText({ text: video.url, label: "Watch link copied" });
        };
      if (toggle)
        toggle.onclick = async () => {
          toggle.disabled = true;
          try {
            await hosting({ action: "listing", id: video.id, listed: !listed });
            await showShared();
          } finally {
            toggle.disabled = false;
          }
        };
      row.querySelector("[data-remove]").onclick = () => {
        modal(`<div class="stack"><h2>Remove this shared video?</h2>
        <p>${esc(video.title)} will stop playing at its watch link. Your local recording stays in Recordings.</p></div>
        <div class="actions"><button data-close>Cancel</button><button id="removeLink" class="record">Remove</button></div>`);
        click({
          id: "removeLink",
          run: async () => {
            $("removeLink").disabled = true;
            await hosting({ action: "revoke", id: video.id });
            for (const [directory, ids] of Object.entries(prefs.sharedItems || {}))
              prefs.sharedItems[directory] = ids.filter((id) => id !== video.id);
            storePrefs();
            $("sheet").close();
            await showShared();
          },
        });
      };
      container.querySelector(".sharedRows").append(row);
    }
  } catch (error) {
    if (ticket !== opening) return;
    container.innerHTML = `<div class="emptyLibrary"><p>${esc(error.message)}</p><button id="retryShared">Try again</button></div>`;
    click({ id: "retryShared", run: showShared });
  }
}
function linkOutputsPanel(content) {
  const size = exportDimensions(edit.scene);
  const summary =
    outputName(layoutName()) +
    " · " +
    exportResolution(Math.min(size.width, size.height)) +
    " · " +
    config().exportFps +
    " fps";
  modal(`<div class="outputPanel">${outputsHeader({ destination: "link", summary })}
    <div id="outputBody" class="column">${content}</div></div>`);
  bindDestinations();
}
async function shareSheet({ file = null } = {}) {
  if (busy || !take) return;
  if (playing) await togglePlay();
  const account = await hosting({ action: "session" });
  if (!account.signedIn) return connectToHosting({ next: () => shareSheet({ file }), exporting: !!playback });
  if (!account.active) {
    modal(`<div class="stack"><h2>Sharing unavailable</h2>
    <p>Managed hosting is inactive for ${esc(account.email)}. You can still export your video to this computer.</p>
    <button data-close>Done</button></div>`);
    return;
  }
  (playback ? linkOutputsPanel : modal)(`<div class="stack"><h2>Share a watch link</h2>
    <label class="column">Video title<input id="shareTitle" value="${esc(recordingLabel(take.title))}" maxlength="160"></label>
    <p>${file ? esc(folderName(file)) + " will be uploaded" : "Your current edit will be exported as MP4 and uploaded"} to BlitzRecorder as ${esc(account.email)}.
    Anyone with the link can watch it.</p><small>The source tracks stay on this computer.</small>
    </div><div class="actions">${playback ? "" : "<button data-close>Cancel</button>"}
    <button class="accent" id="startSharing">${file ? "Upload video" : "Export and upload"}</button></div>`);
  click({
    id: "startSharing",
    run: async () => {
      const title = $("shareTitle").value.trim();
      if (!title) return $("shareTitle").focus();
      const output = file || (await exportVideo({ forSharing: true }))?.outputPath;
      if (!output) return;
      await shareVideo({ file: output, title });
    },
  });
}
async function shareVideo({ file, title }) {
  if (busy) return;
  busy = true;
  let stop = false;
  modal(`<div class="stack"><div class="line"><h2 id="shareStatus">Preparing upload…</h2><strong id="sentBytes"></strong></div>
    <progress id="transfer" max="1"></progress><small id="transferNote">The watch link will appear here.</small>
    </div><div class="actions"><button id="stopTransfer">Cancel</button></div>`);
  const cancel = (event) => {
    event.preventDefault();
    stop = true;
    $("stopTransfer").disabled = true;
    $("shareStatus").textContent = "Finishing current request…";
  };
  $("sheet").oncancel = cancel;
  $("stopTransfer").onclick = cancel;
  try {
    const directory = take.directory;
    const info = await native({ cmd: "metadata", directory });
    const asset = info.exports.find((item) => item.name === folderName(file));
    if (!asset) throw Error("The video is no longer in this recording’s folder.");
    const key = new TextEncoder().encode([directory, asset.name, asset.bytes, asset.created].join(":"));
    const hash = await crypto.subtle.digest("SHA-256", key);
    const requestKey = Array.from(new Uint8Array(hash), (n) => n.toString(16).padStart(2, "0")).join("");
    if (stop) {
      $("sheet").close();
      return;
    }
    let data = await hosting({
      action: "begin",
      directory,
      name: asset.name,
      title,
      bytes: asset.bytes,
      duration: asset.duration || map.editedDuration,
      modified: asset.created,
      requestKey,
    });
    while (!stop && data.status === "uploading") {
      const fraction = data.uploaded / data.bytes;
      $("shareStatus").textContent = fraction === 1 ? "Finishing upload…" : "Uploading video…";
      $("sentBytes").textContent = Math.round(100 * fraction) + "%";
      $("transfer").value = fraction;
      data = await hosting({ action: "advance", id: data.id });
    }
    const deadline = Date.now() + 7200000;
    while (!stop && ["queued", "processing"].includes(data.status) && Date.now() < deadline) {
      $("shareStatus").textContent = "Processing video…";
      $("sentBytes").textContent = "";
      $("transferNote").textContent =
        "You can close this window and return to Shared to check on your video.";
      $("stopTransfer").textContent = "Close";
      $("transfer").removeAttribute("value");
      await new Promise((resolve) => setTimeout(resolve, 3000));
      if (!stop) data = await hosting({ action: "status", id: data.id });
    }
    if (stop) {
      await hosting({ action: "cancel" });
      $("sheet").close();
      return;
    }
    if (data.status !== "ready" || !data.url)
      throw Error(data.error || "Open Shared to check the status of this video.");
    prefs.sharedItems ??= {};
    prefs.sharedItems[directory] = Array.from(new Set([...(prefs.sharedItems[directory] || []), data.id]));
    storePrefs();
    modal(`<div class="stack"><h2>Watch link ready</h2>
      <input id="watchLink" readonly value="${esc(data.url)}" aria-label="Watch link"></div>
      <div class="actions"><button data-close>Done</button><button class="accent" id="copyLink">Copy link</button></div>`);
    click({
      id: "copyLink",
      run: async () => {
        await copyText({ text: data.url, label: "Watch link copied" });
        $("copyLink").textContent = "Copied";
      },
    });
  } catch (error) {
    modal(`<div class="stack"><h2>Sharing interrupted</h2><p>${esc(error.message)}</p></div>
      <div class="actions"><button data-close>Close</button><button id="retryShare">Try again</button></div>`);
    click({ id: "retryShare", run: () => shareSheet({ file }) });
  } finally {
    busy = false;
    $("sheet").oncancel = null;
  }
}
