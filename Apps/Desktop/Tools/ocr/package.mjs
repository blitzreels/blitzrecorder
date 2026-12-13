import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { gunzipSync } from "node:zlib";
import { Script } from "node:vm";

if (!process.argv[2]) throw Error("Specify the desktop staging folder.");
const here = dirname(fileURLToPath(import.meta.url));
const build = resolve(here, "../../.build/ocr");
const target = resolve(process.argv[2], "ui");
mkdirSync(build, { recursive: true });
mkdirSync(target, { recursive: true });
for (const name of ["package.json", "package-lock.json"]) copyFileSync(join(here, name), join(build, name));
const windows = process.platform === "win32";
execFileSync(
  windows ? "npm.cmd" : "npm",
  ["ci", "--ignore-scripts", "--no-audit", "--no-fund", "--prefer-offline"],
  {
    cwd: build,
    shell: windows,
    stdio: "inherit",
  },
);

const read = (path) => readFileSync(join(build, "node_modules", path));
const relativeWasm = 'new URL("tesseract-core.wasm",import.meta.url).href';
const library = read("tesseract-wasm/dist/lib.js").toString();
if (!library.includes(relativeWasm))
  throw Error("Check offline WebAssembly loading after the OCR engine upgrade.");
const moduleExports = "export { OCRClient, createOCREngine, layoutFlags, supportsFastBuild };";
if (!library.includes(moduleExports))
  throw Error("Check standalone worker exports after the OCR engine upgrade.");
const encoder = library
  .replace(relativeWasm, '"tesseract-core.wasm"')
  .replaceAll("import.meta.url", "self.location.href")
  .replace(moduleExports, "");
const model = gunzipSync(read("@tesseract.js-data/eng/4.0.0_best_int/eng.traineddata.gz"));
const wasm = (name) => read("tesseract-wasm/dist/tesseract-core" + name + ".wasm").toString("base64");
const worker = [
  encoder,
  readFileSync(join(here, "classifier.js"), "utf8"),
  readFileSync(join(here, "worker.js"), "utf8"),
  "startPrivacyEngine(" +
    JSON.stringify({ model: model.toString("base64"), fast: wasm(""), standard: wasm("-fallback") }) +
    ");",
].join("\n");
new Script(worker);
writeFileSync(
  join(target, "privacy-engine.js"),
  "window.privacyWorkerSource=" + JSON.stringify(worker) + ";\n",
);
const notices = [
  "Tesseract OCR, Tesseract English model and Comlink\nApache License 2.0",
  read("comlink/LICENSE"),
  "Leptonica",
  readFileSync(join(here, "Leptonica.txt")),
  "tesseract-wasm",
  read("tesseract-wasm/LICENSE.md"),
];
writeFileSync(join(target, "OCR-LICENSES.txt"), notices.join("\n\n"));
