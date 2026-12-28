"use strict";

// The leaf_ai plugin in a real Leaf editor: actions hold the paragraph and
// ask the server, answers replace it with Revert / Keep, failures and
// cancels let it go, and the menu, buttons, shortcut and page API run it.
//
// Run: mix test.js

const { test } = require("node:test");
const assert = require("node:assert");
const { skip, editor, caret } = require("./support/editor.cjs");

const CONFIG = {
  actions: [
    { id: "fix", label: "Fix", ask: false, menu: true },
    { id: "german", label: "German", ask: false, menu: false },
    { id: "ask", label: "Ask AI…", ask: true, menu: true }
  ],
  shortcut: "j",
  strings: { working: "Arbeite…", no_answer: "Nichts kam." },
  timeout: 120000
};

const blocks = (e) => Array.from(e._visualEl.children);
const held = (e) => blocks(e).filter((b) => b.hasAttribute("data-leaf-hold")).map((b) => b.textContent);
const lastRequest = (e) => e.pluginSent().filter((p) => p.event === "request").pop();

test("an action holds the paragraph, asks the server, and the writer goes on below", { skip }, () => {
  const e = editor("<p>Teh <strong>cat</strong>.</p><p>Other.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  const id = e.ai.run("fix");
  assert.ok(id);
  assert.deepEqual(held(e), ["Teh cat."]);
  const req = lastRequest(e);
  assert.deepEqual(req.payload, { id, action: "fix", markdown: "Teh **cat**.", before: "", after: "\n\nOther." });
  assert.equal(req.plugin, "leaf_ai");
  assert.equal(blocks(e)[1].textContent, "", "a fresh line below");
  assert.equal(document.querySelector('.leaf-hold-badge[data-kind="working"] span').textContent, "Arbeite…");
  assert.deepEqual(e.ai.pending(), [{ id, action: "fix", markdown: "Teh **cat**.", instruction: null }]);
  e.cleanup();
});

test("the answer replaces it as one step, marked with Revert / Keep; Revert puts it back", { skip }, () => {
  const e = editor("<p>Teh cat.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  const id = e.ai.run("fix");
  const settled = [];
  e.el.addEventListener("leaf-ai:settled", (ev) => settled.push(ev.detail));
  e.server("answer", { id, markdown: "The cat." });
  e.renders[0]({ html: "<p>The cat.</p><p><br></p>" });
  assert.equal(blocks(e)[0].textContent, "The cat.");
  assert.deepEqual(held(e), []);
  assert.equal(settled[0].status, "applied");
  const result = settled[0].result;
  assert.equal(blocks(e)[0].getAttribute("data-leaf-marked"), result);
  const buttons = document.querySelectorAll('.leaf-hold-badge[data-kind="done"] button');
  assert.deepEqual(Array.from(buttons).map((b) => b.textContent), ["Revert", "Keep"]);
  buttons[0].click();
  e.renders[1]({ html: "<p>Teh cat.</p><p><br></p>" });
  assert.equal(blocks(e)[0].textContent, "Teh cat.");
  assert.equal(document.querySelector(".leaf-hold-badge"), null);
  assert.equal(e.sent.filter(([ev]) => ev === "bookmark_result").length, 0);
  e.cleanup();
});

test("Keep drops the mark", { skip }, () => {
  const e = editor("<p>Teh cat.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  const id = e.ai.run("fix");
  let result = null;
  e.el.addEventListener("leaf-ai:settled", (ev) => { result = ev.detail.result; });
  e.server("answer", { id, markdown: "The cat." });
  e.renders[0]({ html: "<p>The cat.</p><p><br></p>" });
  assert.equal(e.ai.keep(result), true);
  assert.equal(blocks(e)[0].hasAttribute("data-leaf-marked"), false);
  assert.equal(document.querySelector(".leaf-hold-badge"), null);
  e.cleanup();
});

test("a failure from the server lets it go, with its message", { skip }, () => {
  const e = editor("<p>Text.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  const id = e.ai.run("fix");
  const settled = [];
  e.el.addEventListener("leaf-ai:settled", (ev) => settled.push(ev.detail));
  e.server("fail", { id, message: "Rate limited" });
  assert.deepEqual(held(e), []);
  assert.equal(document.querySelector('.leaf-hold-badge[data-kind="note"]').textContent, "Rate limited");
  assert.deepEqual([settled[0].status, settled[0].error], ["discarded", "Rate limited"]);
  assert.deepEqual(e.ai.pending(), []);
  e.cleanup();
});

test("Cancel lets it go and tells the server; a late answer changes nothing", { skip }, () => {
  const e = editor("<p>Text.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  const id = e.ai.run("fix");
  const settled = [];
  e.el.addEventListener("leaf-ai:settled", (ev) => settled.push(ev.detail.status));
  document.querySelector('.leaf-hold-badge[data-kind="working"] button').click();
  assert.deepEqual(settled, ["cancelled"], "told once");
  assert.deepEqual(held(e), []);
  assert.deepEqual(e.pluginSent().pop(), { plugin: "leaf_ai", event: "cancel", payload: { id } });
  e.server("answer", { id, markdown: "Changed." });
  assert.equal(e.renders.length, 0);
  assert.equal(blocks(e)[0].textContent, "Text.");
  e.cleanup();
});

test("no answer in time: let go, the server told, the writer told", { skip }, async () => {
  const e = editor("<p>Text.</p>", Object.assign({}, CONFIG, { timeout: 5 }));
  caret(blocks(e)[0].firstChild, 1);
  const id = e.ai.run("fix");
  await new Promise((r) => setTimeout(r, 30));
  assert.deepEqual(held(e), []);
  assert.deepEqual(e.pluginSent().pop().payload, { id });
  assert.equal(document.querySelector('.leaf-hold-badge[data-kind="note"]').textContent, "Nichts kam.");
  e.cleanup();
});

test("an ask action needs an instruction and sends it; others send none", { skip }, () => {
  const e = editor("<p>Screws and glue.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  assert.equal(e.ai.run("ask"), null);
  assert.equal(e.ai.run("ask", { instruction: "   " }), null);
  const id = e.ai.run("ask", { instruction: "  Make a list  " });
  assert.equal(lastRequest(e).payload.instruction, "Make a list");
  assert.equal(e.ai.pending()[0].instruction, "Make a list");
  e.server("fail", { id, message: "x" });
  caret(blocks(e)[0].firstChild, 1);
  e.ai.run("fix", { instruction: "ignored" });
  assert.equal("instruction" in lastRequest(e).payload, false);
  e.cleanup();
});

test("an unknown action runs nothing", { skip }, () => {
  const e = editor("<p>Text.</p>", CONFIG);
  caret(blocks(e)[0].firstChild, 1);
  assert.equal(e.ai.run("delete_everything"), null);
  assert.deepEqual(held(e), []);
  e.cleanup();
});

test("nothing to hold: the writer is told where to put the cursor", { skip }, () => {
  const e = editor("<p><br></p>", CONFIG);
  caret(blocks(e)[0], 0);
  assert.equal(e.ai.run("fix"), null);
  assert.equal(document.querySelector('.leaf-hold-badge[data-kind="note"]').textContent, "Put the cursor in a paragraph first.");
  e.cleanup();
});

test("the menu button opens the menu: menu actions run, the ask box sends", { skip }, () => {
  const e = editor("<p>Alpha.</p><p>Beta.</p>", CONFIG);
  const btn = document.createElement("button");
  btn.setAttribute("data-leaf-plugin-action", "leaf_ai_menu");
  btn.setAttribute("data-leaf-plugin", "leaf_ai");
  btn.setAttribute("data-leaf-plugin-data", '{"menu":true}');
  e.el.insertBefore(btn, e.el.firstChild);

  caret(blocks(e)[1].firstChild, 1);
  document.dispatchEvent(new window.Event("selectionchange"));
  btn.click();
  const menu = document.querySelector(".leaf-ai-menu");
  assert.ok(menu);
  assert.deepEqual(
    Array.from(menu.querySelectorAll("[data-leaf-ai-run] [data-part=label]")).map((b) => b.textContent),
    ["Fix"],
    "German is a button only"
  );
  const fix = menu.querySelector('[data-leaf-ai-run="fix"]');
  assert.ok(fix.querySelector("[data-part=badge] svg"), "a known action has its icon");
  assert.match(fix.querySelector("kbd").textContent, /J$/, "the shortcut is shown on the action it runs");
  assert.equal(menu.firstElementChild.tagName, "FORM", "the ask box heads the menu");
  // Down from the ask box reaches the items, and wraps round.
  menu.querySelector("input").focus();
  const down = () => menu.dispatchEvent(new window.KeyboardEvent("keydown", { key: "ArrowDown", bubbles: true, cancelable: true }));
  down();
  assert.equal(document.activeElement, fix);
  down();
  assert.equal(document.activeElement, menu.querySelector("input"));
  // The ask box: the focus leaves the editor; the paragraph last in is used.
  const input = menu.querySelector("input");
  input.focus();
  window.getSelection().removeAllRanges();
  document.dispatchEvent(new window.Event("selectionchange"));
  input.value = "Shout it";
  menu.querySelector("form").dispatchEvent(new window.Event("submit", { bubbles: true, cancelable: true }));
  assert.equal(document.querySelector(".leaf-ai-menu"), null, "closed");
  const req = lastRequest(e).payload;
  assert.deepEqual([req.action, req.instruction, req.markdown], ["ask", "Shout it", "Beta."]);

  // A second open, then Escape.
  btn.click();
  document.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Escape", bubbles: true }));
  assert.equal(document.querySelector(".leaf-ai-menu"), null);
  e.cleanup();
});

test("an action's own button runs it; Ctrl+J runs the first non-ask action", { skip }, () => {
  const e = editor("<p>One.</p><p>Two.</p>", CONFIG);
  const btn = document.createElement("button");
  btn.setAttribute("data-leaf-plugin-action", "leaf_ai:german");
  btn.setAttribute("data-leaf-plugin", "leaf_ai");
  btn.setAttribute("data-leaf-plugin-data", '{"action":"german"}');
  e.el.insertBefore(btn, e.el.firstChild);
  caret(blocks(e)[0].firstChild, 1);
  btn.click();
  assert.equal(lastRequest(e).payload.action, "german");

  caret(blocks(e)[2].firstChild, 1);
  const ev = new window.KeyboardEvent("keydown", { key: "j", ctrlKey: true, bubbles: true, cancelable: true });
  e._visualEl.dispatchEvent(ev);
  assert.equal(ev.defaultPrevented, true);
  assert.equal(lastRequest(e).payload.action, "fix");
  assert.equal(lastRequest(e).payload.markdown, "Two.");
  e.cleanup();
});

test("the server's run command runs an action on the paragraph last written in", { skip }, () => {
  const e = editor("<p>One.</p><p>Two.</p>", CONFIG);
  caret(blocks(e)[1].firstChild, 1);
  document.dispatchEvent(new window.Event("selectionchange"));
  window.getSelection().removeAllRanges();
  e.server("run", { action: "ask", instruction: "Translate" });
  const req = lastRequest(e).payload;
  assert.deepEqual([req.action, req.instruction, req.markdown], ["ask", "Translate", "Two."]);
  e.cleanup();
});

test("a page answers in the browser: preventDefault keeps the request from the server", { skip }, () => {
  const e = editor("<p>Text.</p>", CONFIG);
  e.el.addEventListener("leaf-ai:request", (ev) => {
    ev.preventDefault();
    e.ai.answer(ev.detail.id, "TEXT.");
  });
  caret(blocks(e)[0].firstChild, 1);
  e.ai.run("fix");
  assert.equal(lastRequest(e), undefined);
  e.renders[0]({ html: "<p>TEXT.</p><p><br></p>" });
  assert.equal(blocks(e)[0].textContent, "TEXT.");
  e.cleanup();
});

test("a read-only editor runs nothing; actions() lists the configured ones", { skip }, () => {
  const e = editor("<p>Text.</p>", CONFIG);
  assert.deepEqual(e.ai.actions().map((a) => a.id), ["fix", "german", "ask"]);
  e._readonly = true;
  caret(blocks(e)[0].firstChild, 1);
  assert.equal(e.ai.run("fix"), null);
  e.cleanup();
  assert.equal(window.LeafAI.editor(e._editorId), null, "gone with the editor");
});
