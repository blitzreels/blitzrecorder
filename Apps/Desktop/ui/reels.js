"use strict";

const reelsCommand = (data) => engine({ command: "desktopReels", ...data });

function reelsRequest(view) {
  return {
    ...payload(),
    inputs: playback.inputs,
    baseRevision: metadata.editRevision,
    keptRanges: map.keptRanges,
    title: recordingLabel(take.title),
    mode: view.mode,
    includeTranscript: view.includeTranscript,
    style: view.style,
    name: view.file,
  };
}

function reelsAccount(status) {
  const account = status.account;
  if (!account)
    return `<div class="column reelsAccount"><strong>Connect your BlitzReels account</strong>
    <small>Sign in through your browser. You’ll choose a workspace before anything is sent.</small></div>`;
  const workspaces = account.workspaces.map(({ id, name, plan }) => ({
    id,
    label: plan ? name + " · " + plan : name,
  }));
  return `<div class="column reelsAccount">
    <div class="line"><strong class="ellipsis">${esc(account.email)}</strong><button class="bare" id="disconnectReels">Disconnect</button></div>
    ${status.remembered ? "" : "<small>Signed in for this session only.</small>"}
    ${
      workspaces.length
        ? `<div class="line field"><span>Workspace</span>${picker({ id: "reelsWorkspace", label: "Workspace", values: workspaces, value: account.selected })}</div>`
        : "<small>You need a workspace before sending a recording.</small>"
    }</div>`;
}

function reelsFiles({ tracks, scenes, transcript: included }) {
  const total = tracks.reduce((bytes, item) => bytes + item.bytes, 0);
  return `<div id="reelsFiles" class="column"><div class="line"><strong>Original tracks</strong>
    <small>${scenes} ${scenes === 1 ? "segment" : "segments"}${included ? " · transcript" : ""} · ${fileSize(total)}</small></div>
    ${tracks
      .map(
        ({ label, role, bytes }) => `<div class="line" data-reels-file="${esc(role)}">
      <span class="ellipsis">${esc(label)}</span><small>${fileSize(bytes)}</small></div>`,
      )
      .join("")}</div>`;
}

function reelsOptions(view) {
  const projectMode = view.mode === "project";
  const sendAs = segment({
    key: "reels-mode",
    value: view.mode,
    values: [
      { id: "project", label: "Editable project" },
      { id: "video", label: "Finished video" },
    ],
  });
  let options;
  if (projectMode) {
    options = `<div class="line field"><span>Look in BlitzReels</span>${picker({
      id: "reelsLook",
      label: "Look in BlitzReels",
      value: view.style,
      values: [
        { id: "asEdited", label: "As edited" },
        { id: "house", label: "House style" },
      ],
    })}</div>
    ${transcript?.segments?.length ? toggle({ id: "reelsTranscript", label: "Include transcript", on: view.includeTranscript }) : ""}
    ${view.plan ? reelsFiles(view.plan) : ""}
    <small class="reelsNotice">Original tracks include cut and muted sections. Send a finished video to keep cuts private and preserve every effect.</small>`;
  } else {
    const versions = [
      { id: "", label: "Current edit · export MP4" },
      ...view.versions.map((file) => ({
        id: file.name,
        label: file.name + " · " + exportDescription(file),
      })),
    ];
    options = `<div class="line field"><span>Video version</span>${picker({
      id: "reelsFile",
      label: "Video version",
      values: versions,
      value: view.file,
    })}</div><small>Only the finished MP4 is sent. The source tracks and transcript stay on this computer.</small>`;
  }
  return `<div class="column field"><span>Send as</span>${sendAs}</div>${options}`;
}

function reelsHeader(view) {
  return view.editor
    ? outputsHeader({ destination: "reels", summary: recordingLabel(take.title) })
    : `<div class="outputsHeader line"><h1>BlitzReels</h1><button class="bare icon" data-close aria-label="Close">${icon("close")}</button></div>`;
}

async function reelsProgress({ view, status }) {
  const sheet = $("sheet");
  modal(`<div class="stack" id="reelsProgress"><h2>BlitzReels</h2><p></p><progress max="1"></progress>
    <div class="actions"><button id="cancelReels">Cancel</button></div></div>`);
  const panel = $("reelsProgress");
  const progress = panel.querySelector("progress");
  const job = status.job;
  click({
    id: "cancelReels",
    run: async () => {
      $("cancelReels").disabled = true;
      await reelsCommand({ action: "cancel", job });
    },
  });
  const prevent = (event) => event.preventDefault();
  sheet.addEventListener("cancel", prevent);
  try {
    while (status.busy && job === status.job) {
      if (!panel.isConnected || !sheet.open) return;
      panel.querySelector("p").textContent = status.message;
      if (status.progress > 0) progress.value = status.progress;
      await new Promise((resolve) => setTimeout(resolve, 200));
      status = await reelsCommand({ action: "status" });
    }
  } finally {
    sheet.removeEventListener("cancel", prevent);
  }
  if (!panel.isConnected || !sheet.open || job !== status.job) return;
  if (status.phase === "sent") {
    modal(`<div class="stack"><h2>Sent to BlitzReels</h2><p>${esc(status.message)}</p>
      <div class="actions"><button data-close>Done</button><button class="accent" id="reelsOpen">Open in BlitzReels${icon("external")}</button></div></div>`);
    click({ id: "reelsOpen", run: () => reelsCommand({ action: "open" }) });
    return;
  }
  if (status.operation === "disconnect" || status.account) {
    prefs.reelsWorkspace = status.account?.selected || "";
    storePrefs();
  }
  view.status = status;
  return renderReels(view);
}

async function runReels({ view, request }) {
  const status = await reelsCommand(request);
  return status.busy ? reelsProgress({ view, status }) : renderReels({ ...view, status });
}

async function sendReels(view) {
  const workspace = view.status.account.selected;
  if (!workspace || !view.editor) return;
  const send = async () => {
    if (view.mode === "video" && !view.file) {
      const result = await exportVideo({ forSharing: true });
      if (!result) return;
      view.file = folderName(result.outputPath);
    }
    await saved;
    return runReels({
      view,
      request: {
        ...reelsRequest(view),
        action: "send",
        workspace,
        confirmedOriginals: view.mode === "project",
      },
    });
  };
  if (view.mode === "video") return send();
  const destination = view.status.account.workspaces.find((item) => item.id === workspace);
  modal(`<div class="stack"><h2>Send original tracks?</h2>
    <p>${esc(destination.name)} will receive the complete files, including cut and muted sections${view.plan.transcript ? " and the full transcript" : ""}.</p>
    ${reelsFiles(view.plan)}
    <div class="actions"><button id="reviewReels">Back</button><button class="accent" id="sendOriginals">Send originals</button></div></div>`);
  click({ id: "reviewReels", run: () => renderReels(view) });
  click({ id: "sendOriginals", run: send });
}

async function renderReels(view) {
  const { status, editor } = view;
  if (status.busy) return reelsProgress({ view, status });
  const revision = ++view.revision;
  let error = status.phase === "failed" ? status.message : "";
  let unavailable = false;
  if (editor) {
    await saved;
    view.plan = null;
    if (view.mode === "project" || view.file) {
      try {
        view.plan = await reelsCommand({ action: "plan", ...reelsRequest(view) });
      } catch (reason) {
        error = reason.message;
        unavailable = true;
      }
    }
    if (revision !== view.revision) return;
  }
  const action = !status.account
    ? "Connect to BlitzReels"
    : !editor
      ? "Open BlitzReels"
      : view.mode === "project"
        ? "Review and send"
        : view.file
          ? "Send video"
          : "Export and send";
  const disabled = editor && status.account && (!status.account.selected || unavailable);
  const scroll = $("reelsPanel") ? $("outputBody").scrollTop : 0;
  modal(`<div class="outputPanel reelsPanel ${editor ? "" : "manage"}" id="reelsPanel">
    ${reelsHeader(view)}
    <div class="column" id="outputBody">
      ${reelsAccount(status)}
      ${editor ? reelsOptions(view) : "<small>Open a recording and choose BlitzReels in Export to send an editable project or a finished video.</small>"}
    </div>
    <div class="column outputAction">
    ${error ? `<small role="alert">${esc(error)}</small>` : ""}
    <button class="accent big" id="reelsAction" ${disabled ? "disabled" : ""}>${icon(status.account && editor ? "send" : "external")}${action}</button>
    </div></div>`);
  $("outputBody").scrollTop = scroll;
  if (editor) bindDestinations();
  if ($("disconnectReels"))
    click({ id: "disconnectReels", run: () => runReels({ view, request: { action: "disconnect" } }) });
  if ($("reelsWorkspace"))
    $("reelsWorkspace").onchange = async (event) => {
      try {
        const workspace = event.target.value;
        view.status = await reelsCommand({ action: "select", workspace });
        prefs.reelsWorkspace = workspace;
        storePrefs();
        await renderReels(view);
      } catch (reason) {
        failure(reason);
      }
    };
  all("[data-reels-mode]").forEach((button) => {
    button.disabled = view.protected && button.dataset.reelsMode === "project";
    button.onclick = () => {
      view.mode = button.dataset.reelsMode;
      renderReels(view).catch(failure);
    };
  });
  if ($("reelsLook"))
    $("reelsLook").onchange = (event) => {
      view.style = event.target.value;
    };
  if ($("reelsTranscript"))
    click({
      id: "reelsTranscript",
      run: () => {
        view.includeTranscript = !view.includeTranscript;
        return renderReels(view);
      },
    });
  if ($("reelsFile"))
    $("reelsFile").onchange = (event) => {
      view.file = event.target.value;
      renderReels(view).catch(failure);
    };
  click({
    id: "reelsAction",
    run: async (event) => {
      event.currentTarget.disabled = true;
      if (!status.account)
        return runReels({ view, request: { action: "connect", workspace: prefs.reelsWorkspace } });
      if (editor) return sendReels(view);
      $("sheet").close();
      await native({ cmd: "openBlitzReels" });
    },
  });
}

async function showReels({ manage = false } = {}) {
  if (busy || recording) return;
  if (!manage && page() === "library" && take) await openEditor(take);
  if (playing) await togglePlay();
  const editor = !manage && page() === "editor" && !!playback;
  const protectedEdit = !!(
    editor &&
    (edit.extras.masks?.length || edit.extras.browserPrivacy?.options?.enabled)
  );
  const status = await reelsCommand({ action: "status" });
  const view = {
    editor,
    status,
    mode: protectedEdit ? "video" : "project",
    protected: protectedEdit,
    file: "",
    style: "asEdited",
    includeTranscript: false,
    revision: 0,
    versions: editor
      ? metadata.exports.filter(
          (file) =>
            file.name.endsWith(".mp4") && (!protectedEdit || file.editRevision === metadata.editRevision),
        )
      : [],
  };
  if (!init.smoke && !status.account && !status.busy && status.phase === "idle") {
    return runReels({ view, request: { action: "restore", workspace: prefs.reelsWorkspace } });
  }
  return renderReels(view);
}
