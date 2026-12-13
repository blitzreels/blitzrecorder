"use strict";

function privateLine({ words, width, height }) {
  const tokens = [];
  let line = "";
  for (const word of words) {
    const value = word.text.trim();
    if (!value) continue;
    if (line) line += " ";
    tokens.push({ start: line.length, end: line.length + value.length, rect: word.rect });
    line += value;
  }
  const detections = [];
  const claimed = new Set();
  function find({ kind, pattern, check }) {
    for (const match of line.matchAll(pattern)) {
      if (check && !check(match[0])) continue;
      const boxes = tokens.filter(
        (token) => token.end > match.index && token.start < match.index + match[0].length,
      );
      if (!boxes.length || boxes.every((token) => claimed.has(token))) continue;
      boxes.forEach((token) => claimed.add(token));
      const left = Math.min(...boxes.map((t) => t.rect.left));
      const top = Math.min(...boxes.map((t) => t.rect.top));
      const right = Math.max(...boxes.map((t) => t.rect.right));
      const bottom = Math.max(...boxes.map((t) => t.rect.bottom));
      const pad = (bottom - top) * 0.35;
      const x = Math.max(0, (left - pad) / width);
      const y = Math.max(0, (top - pad) / height);
      detections.push({
        kind,
        x,
        y,
        width: Math.min(1, (right + pad) / width) - x,
        height: Math.min(1, (bottom + pad) / height) - y,
      });
    }
  }
  find({ kind: "email", pattern: /[\w.%+'-]+\s*[@＠]\s*[\w-]+(?:\s*\.\s*[\w-]+)+/giu });
  find({
    kind: "secret",
    pattern:
      /\b(?:password|passwd|passcode|secret|access[_ -]?token|api[_ -]?key|authorization|client[_ -]?secret|token)\b\s*[:=]\s*\S.*|\b(?:sk[-_]|gh[pousr]_|github_pat_|AKIA|xox[baprs]-|Bearer\s+)[\w./+=-]{12,}/gi,
  });
  find({
    kind: "iban",
    pattern: /\b[a-z]{2}\d{2}(?:[ ]?[a-z\d]){11,30}\b/gi,
    check: (value) => {
      const code = value.replaceAll(" ", "").toUpperCase();
      let mod = 0;
      for (const c of code.slice(4) + code.slice(0, 4)) {
        const n = parseInt(c, 36);
        mod = (mod * (n > 9 ? 100 : 10) + n) % 97;
      }
      return mod === 1;
    },
  });
  find({
    kind: "card",
    pattern: /\b\d(?:[ -]?\d){12,18}\b/g,
    check: (value) => {
      const digits = Array.from(value.replace(/\D/g, ""), Number).reverse();
      if (new Set(digits).size === 1) return false;
      return (
        digits.reduce((sum, digit, index) => {
          const part = index % 2 ? digit * 2 : digit;
          return sum + (part > 9 ? part - 9 : part);
        }, 0) %
          10 ===
        0
      );
    },
  });
  find({
    kind: "phone",
    pattern: /(?:\+\d{1,3}[\s.-]?)?(?:\(\d{1,4}\)[\s.-]?)?\d(?:[ .-]?\d){5,}\b/g,
    check: (value) => {
      const count = value.replace(/\D/g, "").length;
      return (
        count >= 9 &&
        count <= (value.startsWith("+") ? 15 : 12) &&
        (/[+() -]/.test(value) || count === 10 || count === 11)
      );
    },
  });
  return detections;
}

function privateAreas({ words, flags, width, height }) {
  const areas = [];
  let line = [];
  function finish() {
    if (line.length) areas.push(...privateLine({ words: line, width, height }));
    line = [];
  }
  for (const word of words) {
    if (word.flags & flags.StartOfLine) finish();
    line.push(word);
    if (word.flags & flags.EndOfLine) finish();
  }
  finish();
  return areas;
}
if (typeof module !== "undefined") module.exports = { privateAreas };
