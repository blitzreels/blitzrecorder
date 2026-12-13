"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { stableWindow } = require("../ui/window-follow.js");

const current = { id: "1", owner: "42" };
const next = { id: "2", owner: "27" };

test("following waits for a stable window and process", () => {
  const state = { current };
  const transient = { ...next, owner: "34" };
  assert.equal(stableWindow({ state, candidate: transient }), null);
  assert.equal(stableWindow({ state, candidate: next }), null);
  assert.equal(stableWindow({ state, candidate: null }), null);
  assert.equal(stableWindow({ state, candidate: next }), null);
  assert.equal(stableWindow({ state, candidate: next }), next);
  assert.equal(stableWindow({ state, candidate: current }), null);
  assert.equal(stableWindow({ state, candidate: current }), null);
});

test("dismissing a window lasts until focus changes to another application window", () => {
  const state = { current, dismissed: "2/27", pending: "2/27" };
  assert.equal(stableWindow({ state, candidate: next }), null);
  assert.equal(stableWindow({ state, candidate: null }), null);
  assert.equal(stableWindow({ state, candidate: next }), null);
  assert.equal(stableWindow({ state, candidate: next }), null);
  assert.equal(stableWindow({ state, candidate: current }), null);
  assert.equal(stableWindow({ state, candidate: next }), null);
  assert.equal(stableWindow({ state, candidate: next }), next);
});
