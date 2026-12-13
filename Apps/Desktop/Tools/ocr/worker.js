"use strict";

async function startPrivacyEngine({ model, fast, standard }) {
  function bytes(data) {
    const decoded = atob(data);
    const result = new Uint8Array(decoded.length);
    for (let i = 0; i < decoded.length; i++) result[i] = decoded.charCodeAt(i);
    return result;
  }
  try {
    const engine = await createOCREngine({ wasmBinary: bytes(supportsFastBuild() ? fast : standard) });
    engine.loadModel(bytes(model));
    engine.setVariable("tessedit_pageseg_mode", "11");
    engine.setVariable("user_defined_dpi", "150");
    self.onmessage = ({ data }) => {
      const { width, height } = data;
      try {
        if (data.glance) {
          engine.loadImage(data.glance);
          self.postMessage({ text: engine.getText().trim().slice(0, 2048) });
          return;
        }
        engine.loadImage(data);
        const words = engine.getTextBoxes("word");
        self.postMessage({ areas: privateAreas({ words, flags: layoutFlags, width, height }) });
      } catch {
        self.postMessage({ error: "Couldn’t read this frame. Try drawing a box instead." });
      } finally {
        engine.clearImage();
      }
    };
    self.postMessage({ ready: true });
  } catch {
    self.postMessage({ error: "Text recognition could not start on this device." });
  }
}
