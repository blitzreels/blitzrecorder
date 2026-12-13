"use strict";

function callLine({ time, text, label, active }) {
  const name = label ? `<b>${esc(label)}</b> ` : "";
  const content = `<time>${timecode(time)}</time><span>${name}${esc(text)}</span>`;
  return active
    ? `<div class="callLine">${content}</div>`
    : `<button type="button" class="callLine" data-call-time="${time}">${content}</button>`;
}

function callList({ title, items, active }) {
  if (!items?.length) return "";
  return (
    `<h4>${title}</h4>` +
    items
      .map((item) => {
        const value = item.match(/^\[((?:\d+:)?\d+:\d+)\]\s*(.+)$/s);
        if (!value) return `<p>${esc(item)}</p>`;
        const time = value[1].split(":").reduce((seconds, part) => 60 * seconds + Number(part), 0);
        return callLine({ time, text: value[2], label: "", active });
      })
      .join("")
  );
}

function callSummary(doc) {
  const notes = doc.recap || doc.notes;
  const active = doc.recording;
  const marks = doc.marks.map((item) => {
    const row = callLine({ time: item.time, text: item.title || "Marked moment", label: "", active });
    return item.screenshot
      ? `<div class="callMark">${row}<img data-call-image="${esc(item.screenshot)}" alt="Screen at ${timecode(item.time)}" hidden></div>`
      : row;
  });
  const screens = doc.screenMoments.map((item) =>
    callLine({
      time: item.time,
      text: item.text,
      label: item.window || item.app,
      active,
    }),
  );
  return [
    notes.summary ? `<h4>Summary</h4><p>${esc(notes.summary)}</p>` : "",
    callList({ title: "Decisions", items: notes.decisions, active }),
    callList({ title: "To-dos", items: notes.actionItems, active }),
    callList({ title: "Open questions", items: notes.openQuestions, active }),
    marks.length ? `<h4>Marked moments</h4>${marks.join("")}` : "",
    notes.followUpEmail
      ? `<div class="line"><h4>Follow-up email</h4>${tool({ id: "copyFollowUp", glyph: "copy", label: "Copy email draft" })}</div><p>${esc(notes.followUpEmail)}</p>`
      : "",
    screens.length
      ? `<details><summary>On screen · ${screens.length}</summary>${screens.join("")}</details>`
      : "",
  ].join("");
}

function callStatus({ state, tab }) {
  if (state.error) return state.error;
  const doc = state.document;
  if (!doc) return "Opening notes…";
  if (state.finishing) return "Finishing the transcript…";
  if (tab === "Ask" && state.asking) return "Answering on this device…";
  if (tab === "Notes" && state.writing) return doc.recording ? "Updating notes…" : "Writing the recap…";
  if (tab !== "Transcript" && !state.model)
    return "For summaries and questions, download the notes model in Settings › Transcription.";
  if (!doc.recording)
    return tab === "Transcript"
      ? "Saved with this recording"
      : "Generated locally · Check details before sharing";
  if (tab === "Notes") return "Updates as you talk";
  if (tab === "Ask") return "Answered on this device from this call";
  if (!state.listens) return "Live transcription is off for this recording.";
  if (paused) return "Recording paused";
  return doc.lines.length ? "Listening" : "Listening · Words appear a few seconds after you speak";
}

function mountCallNotes({ call, target, tab }) {
  const active = call === liveCall;
  const modes = ["Transcript", "Notes", "Ask"].map((id) => ({ id, label: id }));
  target.innerHTML = `<div class="callPanel column">
    <div class="row callHead">${segment({ key: "call-tab", values: modes, value: tab })}
      ${active ? tool({ id: "panelMark", glyph: "mark", label: "Mark this moment" }) : ""}
      ${tool({ id: "refreshNotes", glyph: "refresh", label: "Update notes" })}
      ${tool({ id: "copyNotes", glyph: "copy", label: "Copy notes" })}
    </div>
    <small class="callStatus" role="status"></small>
    <div class="callBody" tabindex="0"></div>
    <form class="row" hidden><input type="text" autocomplete="off" class="grow" aria-label="Ask about this call" placeholder="Ask about this call…" maxlength="500" required>
    <button class="accent" type="submit">Ask</button></form></div>`;
  const root = target.firstElementChild;
  const body = root.querySelector(".callBody");
  const status = root.querySelector(".callStatus");
  const form = root.querySelector("form");
  const input = form.querySelector("input");
  const submit = form.querySelector("button");
  const refresh = root.querySelector("#refreshNotes");
  const buttons = [...root.querySelectorAll("[data-call-tab]")];
  const copy = root.querySelector("#copyNotes");
  const alive = () =>
    !call.stopped && root.isConnected && (!root.closest("dialog") || root.closest("dialog").open);
  let previous,
    question = "";
  const ask = () => {
    if (!question && !call.state.answer)
      return "<p>Ask what was agreed, what happens next or what you missed.</p>";
    return `<h4>${esc(question)}</h4><p>${esc(call.state.answer || (call.state.asking ? "Thinking…" : ""))}</p>`;
  };
  const failed = (error) => {
    if (alive()) status.textContent = error.message;
  };
  const schedule = () => {
    clearTimeout(call.timer);
    const state = call.state;
    if (alive() && (active || state.asking || state.writing || state.finishing || state.pending))
      call.timer = setTimeout(poll, state.asking ? 350 : 1200);
  };
  const poll = async () => {
    if (alive()) await liveRequest({ call, action: "read" }).catch(failed);
  };
  call.render = () => {
    if (!alive()) return;
    const state = call.state;
    const doc = state.document;
    status.textContent = call.error || callStatus({ state, tab });
    status.classList.toggle("warning", !!(call.error || state.error));
    for (const button of buttons) {
      const current = button.dataset.callTab === tab;
      button.classList.toggle("active", current);
      button.setAttribute("aria-pressed", String(current));
    }
    const waiting = state.writing || state.asking || state.finishing;
    const ready = state.model && (doc?.lines.length || doc?.screenMoments.length);
    form.hidden = tab !== "Ask";
    submit.disabled = input.disabled = !ready || waiting;
    refresh.hidden = tab !== "Notes" || !state.model;
    refresh.disabled = !ready || waiting;
    copy.disabled = !doc || (tab === "Ask" && !state.answer);
    schedule();
    const key = tab + state.revision + (tab === "Ask" ? question + state.answer : "");
    if (previous === key || !doc) return;
    const sameTab = previous?.startsWith(tab);
    previous = key;
    const top = body.scrollTop;
    const follow = body.scrollHeight - top - body.clientHeight < 28;
    let markup;
    if (tab === "Transcript") {
      markup = doc.lines
        .map((line) =>
          callLine({
            time: line.start,
            label: line.source === "microphone" ? "You" : "Call",
            text: line.text,
            active,
          }),
        )
        .join("");
    } else if (tab === "Notes") markup = callSummary(doc);
    else markup = ask();
    body.innerHTML =
      markup ||
      `<p class="callEmpty">${tab === "Transcript" ? "No speech yet" : active ? "Mark a moment to find it here." : "No notes or marked moments."}</p>`;
    for (const button of body.querySelectorAll("[data-call-time]"))
      button.onclick = () => {
        root.closest("dialog")?.close();
        seek(Number(button.dataset.callTime)).catch(failure);
      };
    for (const image of body.querySelectorAll("[data-call-image]")) {
      engine({ command: "liveThumbnail", directory: call.directory, image: image.dataset.callImage })
        .then(({ jpeg }) => {
          if (!image.isConnected) return;
          image.src = "data:image/jpeg;base64," + jpeg;
          image.hidden = false;
        })
        .catch(() => {});
    }
    const email = body.querySelector("#copyFollowUp");
    if (email)
      email.onclick = () => copyText({ text: doc.recap.followUpEmail, label: "Draft copied" }).catch(failed);
    const sticky = tab === "Ask" || (tab === "Transcript" && active);
    body.scrollTop = sticky && (!sameTab || follow) ? body.scrollHeight : sameTab ? top : 0;
  };
  for (const button of buttons)
    button.onclick = () => {
      tab = button.dataset.callTab;
      call.render();
      if (tab === "Ask") input.focus();
    };
  if (active) root.querySelector("#panelMark").onclick = () => markLiveMoment().catch(failed);
  refresh.onclick = () => liveRequest({ call, action: "update" }).catch(failed);
  form.onsubmit = (event) => {
    event.preventDefault();
    if (!input.value.trim() || submit.disabled) return;
    question = input.value.trim();
    input.value = "";
    submit.disabled = true;
    liveRequest({ call, action: "ask", question }).catch((error) => {
      input.value = question;
      submit.disabled = false;
      failed(error);
    });
  };
  copy.onclick = async () => {
    try {
      if (tab === "Ask") return await copyText({ text: call.state.answer, label: "Answer copied" });
      const state = await liveRequest({ call, action: "read", complete: true });
      const text =
        tab === "Notes"
          ? state.markdown
          : state.document.lines
              .map(
                (line) =>
                  `[${timecode(line.start)}] ${line.source === "microphone" ? "You" : "Call"}: ${line.text}`,
              )
              .join("\n");
      if (text) await copyText({ text, label: tab + " copied" });
    } catch (error) {
      failed(error);
    }
  };
  call.render();
  if (!call.state.document) poll();
}

function openCallNotes() {
  const call = callState(take.directory);
  modal(`<div class="stack"><div class="line"><h2>Call notes</h2><button data-close>Done</button></div>
    <div id="callSheet"></div></div>`);
  mountCallNotes({ call, target: $("callSheet"), tab: "Notes" });
}
