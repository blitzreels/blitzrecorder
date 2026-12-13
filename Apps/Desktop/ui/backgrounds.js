"use strict";

const canvasLooks = [
  { id: "black", label: "Full", padding: 0, corners: 0, shadow: false },
  { id: "tide", label: "Tide", padding: 0.04, corners: 0.02, shadow: true },
  { id: "bloom", label: "Bloom", padding: 0.065, corners: 0.04, shadow: true },
  { id: "linen", label: "Linen", padding: 0.09, corners: 0.025, shadow: true },
];
const canvasKeys = [
  "canvasPadding",
  "screenCornerRadius",
  "screenShadowEnabled",
  "cameraCornerRadius",
  "cameraShadowEnabled",
  "screenContentMode",
  "cameraContentMode",
  "screenCropAmount",
  "screenCropPosition",
  "cameraCropAmount",
  "cameraCropPosition",
  "secondCameraCropAmount",
  "secondCameraCropPosition",
  "screenOpacity",
  "cameraOpacity",
  "secondCameraOpacity",
];
const backgroundMoves = () =>
  selectedSection()?.layout.backgroundAnimated ?? edit.extras.backgroundAnimated ?? false;
const fullBackdrop = () => currentScene().backdrop ?? edit.extras.backdrop ?? currentScene().backgroundStyle;
const backgroundPreset = (id) =>
  init.backgrounds.presets.find((item) => item.id === (init.backgrounds.aliases[id] ?? id));
const shortSide = () => Math.min(edit.scene.canvasWidth, edit.scene.canvasHeight);
let recentImages = [];
let lookTimer;
let shownLook;

function currentBackground() {
  const full = fullBackdrop();
  const [id, effect] = full.split("|");
  const preset = backgroundPreset(id);
  if (preset) return preset;
  if (/^color:[0-9a-f]{6}$/i.test(id)) return { id, label: "Custom color", color: "#" + id.slice(6) };
  if (id.startsWith("image:")) {
    const photo = recentImages.find((item) => item.id === id);
    const missing = page() !== "capture" && metadata?.missingBackgrounds?.includes(full);
    return {
      id,
      label: missing ? "Image missing" : "Your image",
      missing,
      thumbnail: photo?.thumbnail,
      blur: effect?.split("=")[1] || "none",
    };
  }
  return { id: "", label: "Mac background" };
}

function canvasDraft({ target, id, look }) {
  const part = target.extras.segments.filter((section) => section.time <= position).at(-1)?.layout;
  const canvas = part || target.scene;
  const portable = Object.entries(init.backgrounds.aliases).find(([, label]) => label === id)?.[0];
  const base = part || target.extras;
  base.backdrop = id;
  if (!init.backgrounds.motion.includes(id)) base.backgroundAnimated = false;
  canvas.backgroundStyle = portable || (id === "black" ? "black" : "midnight");
  if (look) {
    canvas.canvasPadding = look.padding;
    canvas.screenCornerRadius = look.corners * shortSide();
    canvas.screenShadowEnabled = look.shadow;
    base.backgroundAnimated = false;
  } else if (!(canvas.canvasPadding ?? target.scene.canvasPadding) && !activePause()) {
    canvas.canvasPadding = 0.04;
  }
}
function chooseBackground(id) {
  change(() => canvasDraft({ target: edit, id, look: null }));
  inspector();
}
function canvasLookRow() {
  const sections = edit.extras.segments;
  const scope = sections.length
    ? "Part " + (sections.indexOf(selectedSection()) + 2) + " of " + (sections.length + 1)
    : "Whole video";
  const current = currentScene();
  const value = currentBackground().id;
  return `<div class="line"><h3>Canvas look</h3><small>${scope}</small></div><div class="lookRow">
    ${canvasLooks
      .map((look) => {
        const active =
          look.id === value &&
          Math.abs(look.padding - current.canvasPadding) < 0.0001 &&
          Math.abs(look.corners * shortSide() - current.screenCornerRadius) < 0.25 &&
          look.shadow === current.screenShadowEnabled;
        return `<button class="look" aria-pressed="${active}" data-look="${look.id}" title="Apply ${look.label} to this segment">
        <span style="background-image:url('gradients/${backgroundPreset(look.id).file}-0.jpg')">
          <i style="inset:${look.padding * 104}%;border-radius:${look.corners * 120}%"></i></span>${look.label}</button>`;
      })
      .join("")}</div>`;
}
function clearLookPreview(restore) {
  clearTimeout(lookTimer);
  const old = shownLook;
  shownLook = null;
  if (restore && old && old.opening === opening && page() === "editor" && old.edit === edit && playback)
    native({ cmd: "setSceneStyle", ...payload() }).catch(failure);
}
function bindLooks() {
  if (!document.querySelector(".lookRow")) return;
  const tiles = all(".look i");
  clipPreview(take.directory).then((result) => {
    if (result) for (const tile of tiles) tile.style.backgroundImage = `url("${result.image}")`;
  });
  for (const button of all("[data-look]")) {
    const look = canvasLooks.find((item) => item.id === button.dataset.look);
    button.onpointerenter = () => {
      if (playing || busy || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
      clearTimeout(lookTimer);
      const ticket = opening;
      lookTimer = setTimeout(async () => {
        if (ticket !== opening || !button.isConnected || playing || busy) return;
        const draft = copy(payload());
        canvasDraft({ target: draft, id: look.id, look });
        shownLook = { opening, edit };
        try {
          await native({ cmd: "setSceneStyle", ...draft });
        } catch (error) {
          if (ticket === opening) failure(error);
        }
      }, 130);
    };
    button.onpointerleave = () => clearLookPreview(true);
    button.onclick = () => {
      clearLookPreview(false);
      change(() => canvasDraft({ target: edit, id: look.id, look }));
      inspector();
    };
  }
}

function swatch({ item, current }) {
  const art = item.file
    ? `url('gradients/${item.file}-0.jpg')`
    : item.thumbnail
      ? `url('data:image/jpeg;base64,${item.thumbnail}')`
      : "";
  const active = item.id === current.id;
  return `<button data-bg="${esc(item.id)}" title="${esc(item.label || "Your image")}" aria-label="${esc(item.label || "Your image")}" aria-pressed="${active}"
    class="${active ? "active" : ""}" style="background-image:${art || "none"};background-color:${item.color || "var(--fill)"}">${art || item.color ? "" : icon("photo")}</button>`;
}
function backgroundPalette() {
  const current = currentBackground();
  const featured = ["tide", "bloom", "linen", "iris", "midnight", "graphite"].map(backgroundPreset);
  if (current.id && !featured.some((item) => item.id === current.id)) featured.splice(0, 1, current);
  const byId = (ids) => ids.map(backgroundPreset).filter(Boolean);
  const group = ({ title, items }) =>
    items.length
      ? `<h4>${title}</h4>
    <div class="swatches">${items.map((item) => swatch({ item, current })).join("")}</div>`
      : "";
  const wallpaper = init.backgrounds.presets.filter((item) => item.id.startsWith("macos-"));
  const bright = byId(["peach", "sorbet", "mint", "sky", "lilac", "citrus", "flamingo", "electric"]);
  const folds = byId(["tide", "bloom", "linen", "iris"]);
  const custom = current.id.startsWith("image:");
  const other = init.backgrounds.presets.filter(
    (item) => ![...bright, ...folds, ...wallpaper].includes(item),
  );
  const expanded = $("moreBackgrounds")?.open || custom;
  return `<div class="swatches featured">${featured.map((item) => swatch({ item, current })).join("")}
    <button id="allBackgrounds" aria-label="More backgrounds" title="More backgrounds" aria-expanded="${!!expanded}">${icon("more")}</button></div>
    ${init.backgrounds.motion.includes(current.id) ? toggle({ id: "backgroundMotion", label: "Gentle motion", on: backgroundMoves() }) : ""}
    ${!currentScene().canvasPadding && !activePause() ? "<small>Choose a background to add 4% spacing.</small>" : ""}
    ${current.missing ? "<p class='danger'>Restore the Backgrounds folder or choose a new image before export.</p>" : ""}
    <details id="moreBackgrounds" ${expanded ? "open" : ""}><summary>More backgrounds</summary>
    <div class="backgroundList column">
      ${group({ title: "Folds", items: folds })}
      <h4>Custom</h4>
      <div class="row"><button id="chooseImage" class="grow">${icon("photo")}Image</button>
       <input id="backgroundImage" type="file" accept="image/jpeg,image/png,image/webp" hidden>
       <button class="grow" id="chooseColor"><i style="background:${current.color || "#afb1cb"}"></i>Color</button>
       <input type="color" aria-label="Custom color" id="customColor" value="${current.color || "#212126"}"></div>
      ${recentImages.length ? `<div class="swatches">${recentImages.map((item) => swatch({ item, current })).join("")}</div>` : ""}
      ${
        custom
          ? `<div class="line">Blur${segment({
              key: "blurphoto",
              value: current.blur,
              values: [
                { id: "none", label: "None" },
                { id: "light", label: "Light" },
                { id: "strong", label: "Strong" },
              ],
            })}</div>`
          : ""
      }
      ${group({ title: "Wallpapers", items: wallpaper })}
      ${group({ title: "Bright", items: bright })}
      ${group({ title: "Dark", items: other })}
    </div></details>`;
}

function photoJPEG({ image, limit, quality }) {
  const scale = Math.min(1, limit / Math.max(image.naturalWidth, image.naturalHeight));
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
  canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
  const ctx = canvas.getContext("2d", { alpha: false });
  ctx.imageSmoothingQuality = "high";
  ctx.drawImage(image, 0, 0, canvas.width, canvas.height);
  return canvas.toDataURL("image/jpeg", quality).split(",")[1];
}
async function importBackground(file) {
  if (!file || busy || recording) return;
  if (file.size > 32 * 1024 * 1024 || !["image/jpeg", "image/png", "image/webp"].includes(file.type))
    throw Error("Choose a JPEG, PNG or WebP up to 32 MB.");
  const ticket = opening;
  const url = URL.createObjectURL(file);
  const image = new Image();
  try {
    image.src = url;
    try {
      await image.decode();
    } catch {
      throw Error("Unable to read this image. Choose a JPEG, PNG or WebP.");
    }
    if (!image.naturalWidth || !image.naturalHeight || image.naturalWidth * image.naturalHeight > 100000000)
      throw Error("Choose an image under 100 megapixels.");
    if (ticket !== opening) return;
    const asset = await engine({
      command: "storeDesktopImage",
      jpeg: photoJPEG({ image, limit: 4096, quality: 0.94 }),
      thumbnail: photoJPEG({ image, limit: 224, quality: 0.82 }),
    });
    recentImages = [asset, ...recentImages].slice(0, 8);
    if (ticket === opening && !busy && !recording) chooseBackground(asset.id);
  } finally {
    URL.revokeObjectURL(url);
  }
}
function bindBackgrounds() {
  bindLooks();
  if (!$("moreBackgrounds")) return;
  if ($("backgroundMotion"))
    click({
      id: "backgroundMotion",
      run: () => {
        const active = backgroundMoves();
        change(() => ((selectedSection()?.layout || edit.extras).backgroundAnimated = !active));
        inspector();
      },
    });
  for (const button of all("[data-bg]")) button.onclick = () => chooseBackground(button.dataset.bg);
  click({
    id: "allBackgrounds",
    run: () => {
      const options = $("moreBackgrounds");
      options.open = !options.open;
      if (options.open) options.scrollIntoView({ block: "nearest" });
    },
  });
  $("moreBackgrounds").ontoggle = () => {
    $("allBackgrounds")?.setAttribute("aria-expanded", String(!!$("moreBackgrounds")?.open));
  };
  $("backgroundImage").onchange = (event) => importBackground(event.target.files[0]).catch(failure);
  $("chooseImage").onclick = () => $("backgroundImage").click();
  $("chooseColor").onclick = () => $("customColor").click();
  $("customColor").onchange = ({ target }) =>
    chooseBackground("color:" + target.value.slice(1).toUpperCase());
  for (const button of all("[data-blurphoto]"))
    button.onclick = () => {
      const level = button.dataset.blurphoto;
      chooseBackground(currentBackground().id + (level === "none" ? "" : "|blur=" + level));
    };
}
