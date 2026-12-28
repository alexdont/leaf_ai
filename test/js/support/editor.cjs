"use strict";

// A Leaf editor in jsdom with the leaf_ai plugin running, driven the way the
// real hook drives it. Leaf's script comes from LEAF_JS (set by `mix test.js`
// to deps/leaf), the plugin from this checkout.

const path = require("node:path");

let JSDOM = null;
try {
  ({ JSDOM } = require("jsdom"));
} catch (_) {
  // Left null; callers skip.
}

const leafJs = process.env.LEAF_JS || path.join(__dirname, "../../../deps/leaf/priv/static/assets/leaf.js");
const available = JSDOM !== null;
const skip = available ? false : "jsdom not installed — run `npm install` in the leaf_ai checkout";

let proto = null;

function load() {
  if (proto) return proto;
  const dom = new JSDOM("<!doctype html><html><body></body></html>", { pretendToBeVisual: true });
  global.window = dom.window;
  global.document = dom.window.document;
  global.Node = dom.window.Node;
  global.Range = dom.window.Range;
  global.NodeFilter = dom.window.NodeFilter;
  global.Event = dom.window.Event;
  global.KeyboardEvent = dom.window.KeyboardEvent;
  global.getComputedStyle = dom.window.getComputedStyle.bind(dom.window);
  if (!global.navigator) global.navigator = dom.window.navigator;
  // The CSS Custom Highlight API, which jsdom lacks, as a browser has it.
  dom.window.Highlight = class {
    constructor() { this.ranges = []; }
    add(r) { this.ranges.push(r); }
  };
  dom.window.CSS = { highlights: new Map() };
  dom.window.LeafHooks = dom.window.LeafHooks || {};
  require(leafJs);
  require("../../../priv/static/assets/leaf_ai.js");
  proto = dom.window.LeafHooks.Leaf;
  return proto;
}

let seq = 0;

// An editor over `html` running leaf_ai with `config` (what LeafAI.plugins/2
// puts under "leaf_ai"). `e.sent` records what it pushed to the server;
// `e.renders` the replies the server would give to a document render.
function editor(html, config) {
  const base = load();
  const wrap = document.createElement("div");
  const id = "ed-" + ++seq;
  wrap.setAttribute("data-editor-id", id);
  wrap.setAttribute("data-leaf-plugins", JSON.stringify({ leaf_ai: config }));
  const host = document.createElement("div");
  host.setAttribute("contenteditable", "true");
  host.innerHTML = html;
  wrap.appendChild(host);
  document.body.appendChild(wrap);

  const e = Object.create(base);
  const noop = () => {};
  Object.assign(e, {
    _visualEl: host,
    el: wrap,
    _mode: "visual",
    _readonly: false,
    _editorId: id,
    _debounceMs: 0,
    _sourceBlock: null,
    _syncFormInput: noop,
    _computeDirty: () => false,
    _historyCapture: noop,
    _historyCaptureNow: noop,
    _debouncedPushVisualChange: noop,
    _updateToolbarState: noop,
    _updateSourceBlock: noop,
    _updateCounts: noop,
    _refreshSourceBlock: noop,
    _normalizeRenderedHtml: noop,
    _ensureListItemPlaceholders: noop,
    _resolveWikiLinks: noop,
    _exitAllSourceMode: noop,
  });
  e.sent = [];
  e.renders = [];
  e.pushEventTo = (_el, event, payload, reply) => {
    e.sent.push([event, payload]);
    if (event === "bookmark_render") e.renders.push(reply);
  };
  e._setupHolds();
  e._setupDecorations();
  e._setupPlugins();
  e.ai = window.LeafAI.editor(id);
  e.pluginSent = () => e.sent.filter(([ev]) => ev === "plugin_event").map(([, p]) => p);
  // The server's answer arriving, as Leaf.push_plugin/5 delivers it.
  e.server = (event, payload) => e._handleCommand({ action: "plugin", plugin: "leaf_ai", event, payload });
  e.cleanup = () => {
    e._teardownPlugins();
    e._decoTeardown();
    e._holdTeardown();
    document.querySelectorAll(".leaf-ai-card").forEach((m) => m.remove());
    wrap.remove();
    document.querySelectorAll(".leaf-ai-menu").forEach((m) => m.remove());
  };
  return e;
}

function caret(node, offset) {
  const r = document.createRange();
  r.setStart(node, offset);
  r.collapse(true);
  const sel = window.getSelection();
  sel.removeAllRanges();
  sel.addRange(r);
}

module.exports = { available, skip, editor, caret };
