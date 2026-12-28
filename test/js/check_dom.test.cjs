"use strict";

// The grammar check: an action with `check: true` reads the paragraphs,
// asks the server, underlines what comes back by kind, and a press shows a
// card with the fix, Apply and Ignore. A check again sends only what changed.
//
// Run: mix test.js

const { test } = require("node:test");
const assert = require("node:assert");
const { skip, editor, caret } = require("./support/editor.cjs");

const CONFIG = {
  actions: [
    { id: "check", label: "Check grammar", check: true, ask: false, menu: true },
    { id: "fix", label: "Fix", ask: false, menu: true }
  ],
  shortcut: "j",
  strings: {},
  timeout: 120000
};

const blocks = (e) => Array.from(e._visualEl.children);
const checks = (e) => e.pluginSent().filter((p) => p.event === "check").map((p) => p.payload);
const painted = (kind) => {
  const h = window.CSS.highlights.get("leaf-leaf_ai_check-" + kind);
  return h ? h.ranges.map((r) => r.toString()) : [];
};
const lastNote = () => {
  const notes = document.querySelectorAll('.leaf-hold-badge[data-kind="note"]');
  return notes.length ? notes[notes.length - 1].textContent : null;
};

// The card for an underline, as a press on it opens it.
async function press(e, quote) {
  const proto = window.Range.prototype;
  const had = proto.getClientRects;
  proto.getClientRects = function () {
    return this.toString() === quote ? [{ left: 10, top: 10, right: 40, bottom: 30 }] : [];
  };
  try {
    e._visualEl.dispatchEvent(new window.MouseEvent("mousedown", { bubbles: true, clientX: 20, clientY: 20 }));
    await new Promise((r) => setTimeout(r, 5));
  } finally {
    proto.getClientRects = had;
  }
  return document.querySelector(".leaf-ai-card");
}

function checked(e, issues) {
  const id = checks(e).pop().id;
  e.server("issues", { id, issues });
}

test("a check reads the paragraphs, locks nothing, and underlines the issues by kind", { skip }, () => {
  const e = editor("<p>Teh cat wasnt here.</p><pre><code>x=1</code></pre><p>All fine.</p>", CONFIG);
  const found = [];
  e.el.addEventListener("leaf-ai:checked", (ev) => found.push(ev.detail.count));
  assert.ok(e.ai.run("check"));
  const sent = checks(e)[0];
  assert.equal(sent.action, "check");
  assert.deepEqual(sent.blocks, [
    { block: 0, text: "Teh cat wasnt here." },
    { block: 2, text: "All fine." }
  ]);
  assert.equal(e._visualEl.querySelectorAll("[data-leaf-hold]").length, 0, "nothing locked");
  assert.equal(lastNote(), "Checking…");

  checked(e, [
    { block: 0, quote: "Teh", replacement: "The", reason: "Misspelt.", kind: "spelling" },
    { block: 0, quote: "wasnt", replacement: "wasn't", reason: "Needs an apostrophe.", kind: "punctuation" }
  ]);
  assert.deepEqual(painted("spelling"), ["Teh"]);
  assert.deepEqual(painted("punctuation"), ["wasnt"]);
  assert.deepEqual(found, [2]);
  assert.equal(lastNote(), "2 to look at.");
  assert.deepEqual(e.ai.issues().map((i) => [i.text, i.replacement]), [["Teh", "The"], ["wasnt", "wasn't"]]);
  e.cleanup();
});

test("a press shows the card; Apply puts the fix in, the other underline stays", { skip }, async () => {
  const e = editor("<p>Teh <strong>clints</strong> wasnt sure.</p>", CONFIG);
  e.ai.run("check");
  checked(e, [
    { block: 0, quote: "clints", replacement: "clients", reason: "Misspelt.", kind: "spelling" },
    { block: 0, quote: "wasnt", replacement: "weren't", reason: "Plural subject.", kind: "grammar" }
  ]);
  const card = await press(e, "clints");
  assert.ok(card);
  assert.equal(card.querySelector("[data-part=kind]").title, "Spelling");
  assert.equal(card.querySelector("del").textContent, "clints");
  assert.equal(card.querySelector("[data-part=apply]").textContent, "clients", "the fix is the button");
  assert.equal(card.hasAttribute("data-short"), false);
  const active = () => {
    const h = window.CSS.highlights.get("leaf-leaf_ai_active-spelling");
    return h ? h.ranges.map((r) => r.toString()) : [];
  };
  assert.deepEqual(active(), ["clints"], "the words of the open card stand out");
  assert.equal(card.querySelector("[data-part=reason]").textContent, "Misspelt.");
  card.querySelector("[data-part=apply]").click();
  assert.equal(blocks(e)[0].innerHTML, "Teh <strong>clients</strong> wasnt sure.");
  assert.equal(document.querySelector(".leaf-ai-card"), null);
  assert.deepEqual(active(), [], "and stop when it closes");
  assert.deepEqual(painted("grammar"), ["wasnt"]);
  assert.deepEqual(painted("spelling"), []);
  e.cleanup();
});

test("Ignore takes it away, and a check again neither asks nor brings it back", { skip }, async () => {
  const e = editor("<p>Its fine.</p>", CONFIG);
  e.ai.run("check");
  checked(e, [{ block: 0, quote: "Its", replacement: "It's", reason: "", kind: "grammar" }]);
  const card = await press(e, "Its");
  assert.equal(card.querySelector("[data-part=reason]"), null, "no reason, no line");
  assert.ok(card.hasAttribute("data-short"), "one line: a full pill");
  card.querySelector("[data-part=ignore]").click();
  assert.deepEqual(painted("grammar"), []);
  e.ai.run("check");
  assert.equal(checks(e).length, 1, "nothing new to send");
  assert.deepEqual(e.ai.issues(), []);
  assert.equal(lastNote(), "No problems found.");
  e.cleanup();
});

test("a check again sends only the paragraphs changed since", { skip }, () => {
  const e = editor("<p>Teh one.</p><p>Second.</p>", CONFIG);
  e.ai.run("check");
  checked(e, [{ block: 0, quote: "Teh", replacement: "The", reason: "", kind: "spelling" }]);
  blocks(e)[1].firstChild.data = "Secnod.";
  e.ai.run("check");
  assert.deepEqual(checks(e)[1].blocks, [{ block: 1, text: "Secnod." }]);
  checked(e, [{ block: 1, quote: "Secnod", replacement: "Second", reason: "", kind: "spelling" }]);
  assert.deepEqual(painted("spelling"), ["Teh", "Secnod"], "the first one kept from before");
  e.cleanup();
});

test("issues land on their paragraph even after the writer added one above", { skip }, () => {
  const e = editor("<p>Teh one.</p>", CONFIG);
  e.ai.run("check");
  const p = document.createElement("p");
  p.textContent = "New line.";
  e._visualEl.insertBefore(p, e._visualEl.firstChild);
  checked(e, [{ block: 0, quote: "Teh", replacement: "The", reason: "", kind: "spelling" }]);
  assert.deepEqual(painted("spelling"), ["Teh"]);
  assert.equal(e.ai.issues().length, 1);
  e.cleanup();
});

test("a failed check says why and lets the next one run; one at a time", { skip }, () => {
  const e = editor("<p>Text.</p>", CONFIG);
  const id = e.ai.run("check");
  assert.equal(e.ai.run("check"), null, "one at a time");
  e.server("fail", { id, message: "Rate limited" });
  assert.equal(lastNote(), "Rate limited");
  assert.ok(e.ai.run("check"));
  e.cleanup();
});

test("a text too long is not sent", { skip }, () => {
  const e = editor("<p>" + "word ".repeat(9000) + "</p>", CONFIG);
  assert.equal(e.ai.run("check"), null);
  assert.equal(checks(e).length, 0);
  assert.equal(lastNote(), "The text is too long to check at once.");
  e.cleanup();
});

test("Ctrl+J never starts a check; clearIssues takes every underline away", { skip }, () => {
  const e = editor("<p>Teh cat.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  e._visualEl.dispatchEvent(new window.KeyboardEvent("keydown", { key: "j", ctrlKey: true, bubbles: true, cancelable: true }));
  assert.equal(checks(e).length, 0);
  assert.equal(e.pluginSent().pop().payload.action, "fix");
  // A held paragraph is not read for a check: let it go first.
  e.ai.cancel(e.ai.pending()[0].id);
  e.ai.run("check");
  checked(e, [{ block: 0, quote: "cat", replacement: "dog", reason: "", kind: "style" }]);
  e.ai.clearIssues();
  assert.deepEqual(painted("style"), []);
  e.cleanup();
});

test("a browser without the Highlight API is told so, and nothing is sent", { skip }, () => {
  const e = editor("<p>Teh cat.</p>", CONFIG);
  const had = window.CSS;
  window.CSS = {};
  try {
    assert.equal(e.ai.run("check"), null);
    assert.equal(checks(e).length, 0);
    assert.equal(lastNote(), "This browser can't show the underlines of a check.");
  } finally {
    window.CSS = had;
  }
  e.cleanup();
});

test("in the menu a check sits apart, under a rule, with its own badge", { skip }, () => {
  const e = editor("<p>Text.</p>", { ...CONFIG, actions: [...CONFIG.actions, { id: "mine", label: "rhyme it", menu: true }] });
  const btn = document.createElement("button");
  btn.setAttribute("data-leaf-plugin-action", "leaf_ai_menu");
  btn.setAttribute("data-leaf-plugin", "leaf_ai");
  btn.setAttribute("data-leaf-plugin-data", '{"menu":true}');
  e.el.insertBefore(btn, e.el.firstChild);
  btn.click();
  const menu = document.querySelector(".leaf-ai-menu");
  const kids = Array.from(menu.children).map((k) => k.getAttribute("data-leaf-ai-run") || k.getAttribute("data-part"));
  assert.deepEqual(kids, ["fix", "mine", "sep", "check"]);
  assert.equal(menu.querySelector('[data-leaf-ai-run="check"] [data-part=badge]').textContent, "Abc");
  assert.equal(menu.querySelector('[data-leaf-ai-run="mine"] [data-part=badge]').textContent, "R");
  e.cleanup();
});
