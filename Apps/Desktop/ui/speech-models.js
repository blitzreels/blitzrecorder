"use strict";

const includedModel = {
  id: "base",
  name: "Whisper Base",
  detail: "Small and fast. Included with BlitzRecorder.",
  installed: true,
};
let speechModels = [includedModel];
let pendingModel = "";
let chosenModel = "";
let modelRefresh = 0;
let speechRequestID = 0;

function modelLabel(model) {
  return model.bytes >= 1e9 ? (model.bytes / 1e9).toFixed(2) + " GB" : Math.round(model.bytes / 1e6) + " MB";
}

function selectSpeechModel(model) {
  prefs.speechModel = model.id;
  pendingModel = "";
  storePrefs();
}

function speechModelCard(model) {
  const active = model.id === (chosenModel || prefs.speechModel || "base");
  return `<button type="button" class="speechOption" data-speech-model="${esc(model.id)}" aria-pressed="${active}">
    <i aria-hidden="true"></i><span><span class="speechHeading"><b>${esc(model.name)}</b>${model.installed ? "<small>Installed</small>" : ""}</span>
    <small>${esc(model.detail)}</small></span></button>`;
}

function speechModelFooter(model) {
  if (model.received != null) {
    const percentage = Math.floor((100 * model.received) / model.bytes);
    return `<progress class="grow" max="100" value="${percentage}"></progress>
      <small role="status">${model.checking ? "Checking file…" : percentage + "%"}</small>
      <button id="cancelModel">Cancel</button>`;
  }
  if (model.id === "base") return "<small>Ready to transcribe offline.</small>";
  if (model.installed || model.damaged) {
    return `<small class="grow">${model.damaged ? "Remove this incomplete model and download it again." : modelLabel(model) + " installed"}</small>
    <button id="removeModel" ${speechJob || queuedSpeech.length ? "disabled" : ""}>Remove</button>`;
  }
  const transfer = speechModels.some((item) => item.received != null);
  return `<small class="grow">${esc(model.error || (transfer ? "Wait for the other model to finish." : "Download once from Hugging Face. Recordings stay on this device."))}</small>
    <button id="installModel" class="accent" ${transfer ? "disabled" : ""}>Download ${modelLabel(model)}</button>`;
}

function showSpeechModels() {
  const group = $("speechModelList");
  if (!group || page() !== "settings") return;
  const selected = chosenModel || prefs.speechModel || "base";
  const model = speechModels.find((item) => item.id === selected) || includedModel;
  const focus = group.contains(document.activeElement) ? document.activeElement : null;
  group.innerHTML = `<b>Speech model</b><div class="speechOptions">${speechModels.map(speechModelCard).join("")}</div>
    <div class="modelStatus row">${speechModelFooter(model)}</div>`;
  all("[data-speech-model]").forEach((button) => {
    button.onclick = () => {
      const option = speechModels.find((item) => item.id === button.dataset.speechModel);
      chosenModel = option.id;
      if (option.installed) selectSpeechModel(option);
      else if (pendingModel !== chosenModel) pendingModel = "";
      showSpeechModels();
    };
  });
  if (focus?.dataset.speechModel)
    group.querySelector(`[data-speech-model="${focus.dataset.speechModel}"]`)?.focus({ preventScroll: true });
  else if (focus?.id) $(focus.id)?.focus({ preventScroll: true });
  if ($("installModel"))
    click({
      id: "installModel",
      run: () => {
        pendingModel = model.id;
        $("installModel").disabled = true;
        return refreshSpeechModels({ action: "install", model: model.id });
      },
    });
  if ($("cancelModel"))
    click({
      id: "cancelModel",
      run: () => {
        pendingModel = "";
        return refreshSpeechModels({ action: "cancel", model: model.id });
      },
    });
  if ($("removeModel"))
    click({
      id: "removeModel",
      run: () => {
        modal(`<div class="stack"><h2>Remove ${esc(model.name)}?</h2>
      <p>This frees up ${modelLabel(model)}. Your recordings and transcripts will stay here.
      ${prefs.speechModel === model.id ? "Whisper Base will be used for new transcripts." : ""}</p></div>
      <div class="actions"><button data-close>Cancel</button><button id="confirmRemoveModel" class="danger">Remove</button></div>`);
        click({
          id: "confirmRemoveModel",
          run: async () => {
            await refreshSpeechModels({ action: "remove", model: model.id });
            $("sheet").close();
          },
        });
      },
    });
}

async function refreshSpeechModels({ action, model }) {
  clearTimeout(modelRefresh);
  const number = ++speechRequestID;
  try {
    const result = await engine({ command: "speechModels", action, model });
    if (number !== speechRequestID) return;
    speechModels = [includedModel, ...result.models];
    const ready = speechModels.find((item) => item.id === pendingModel && item.installed);
    if (ready) {
      selectSpeechModel(ready);
      notify(ready.name + " is ready");
    }
    const selected = speechModels.find((item) => item.id === prefs.speechModel);
    if (prefs.speechModel && !selected?.installed) selectSpeechModel(includedModel);
    if (speechModels.some((item) => item.received != null)) {
      modelRefresh = setTimeout(() => refreshSpeechModels({ action: "list", model: "" }).catch(failure), 600);
    }
  } finally {
    if (number === speechRequestID) showSpeechModels();
  }
}
