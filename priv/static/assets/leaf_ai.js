/*
 * LeafAI: the AI writing helper as a Leaf plugin.
 *
 * Load it after Leaf's script (or before: Leaf picks it up). An editor runs
 * it when its `plugins` attribute names "leaf_ai" (`LeafAI.plugins/2`).
 *
 * An action holds the writer's paragraph (Leaf's `hold`), asks the server
 * (or the page, through the cancelable `leaf-ai:request` event) and waits;
 * the answer replaces the passage as one undo step and is marked, with
 * Revert / Keep under it. The writer types on below the whole time.
 *
 * Page API: `window.LeafAI.editor(id)` → {actions, run, answer, fail,
 * cancel, pending, revert, keep}.
 */
(function () {
  "use strict";

  var NAME = "leaf_ai";
  var MAX_INSTRUCTION = 2000;

  var DEFAULT_STRINGS = {
    menu: "AI",
    working: "Working…",
    cancel: "Cancel",
    revert: "Revert",
    keep: "Keep",
    no_answer: "No answer came back.",
    conflict: "The text changed, so the answer was not applied.",
    nothing: "Put the cursor in a paragraph first.",
    ask_placeholder: "Tell the AI what to do",
    send: "Send",
    checking: "Checking…",
    no_issues: "No problems found.",
    issues_found: "%{count} to look at.",
    too_long: "The text is too long to check at once.",
    unsupported: "This browser can't show the underlines of a check.",
    apply: "Apply",
    ignore: "Ignore",
    remove: "Remove",
    spelling: "Spelling",
    grammar: "Grammar",
    punctuation: "Punctuation",
    style: "Style"
  };

  // The decoration set of a check, and its look per kind.
  var CHECK = "leaf_ai_check";
  // The words the open card is about, drawn over their underline.
  var ACTIVE = "leaf_ai_active";
  var KINDS = { spelling: 1, grammar: 1, punctuation: 1, style: 1 };
  var MAX_CHECK_TEXT = 40000;

  // The editors running the plugin, by id: their plugin state.
  var editors = {};

  var CSS =
    // The menu: Leaf's own (its slash menu), the ask box its search row.
    ".leaf-ai-menu{position:fixed;z-index:9999;min-width:14.5rem;max-width:19rem;padding:.25rem;border-radius:.6rem;" +
    "background:var(--color-base-100,#fff);color:var(--color-base-content,#1f2937);" +
    "border:1px solid color-mix(in oklab,var(--color-base-content,#1f2937) 14%,transparent);" +
    "box-shadow:0 10px 28px -6px rgba(0,0,0,.18),0 4px 10px -4px rgba(0,0,0,.08);" +
    "font-family:inherit;font-size:.85rem;animation:leaf-popover-in .12s ease-out}" +
    ".leaf-ai-menu form{display:flex;align-items:center;gap:.4rem;margin:-.25rem -.25rem .25rem;padding:.3rem .3rem .3rem .6rem;" +
    "border-bottom:1px solid color-mix(in oklab,var(--color-base-content,#1f2937) 10%,transparent);font-size:.8rem}" +
    ".leaf-ai-menu form:only-child{margin-bottom:-.25rem;border-bottom:0}" +
    ".leaf-ai-menu [data-part=spark]{display:flex;color:var(--color-primary,#3b82f6);flex-shrink:0}" +
    ".leaf-ai-menu input{flex:1;min-width:0;padding:.2rem 0;border:0;outline:none;background:transparent;color:inherit;font:inherit}" +
    ".leaf-ai-menu input::placeholder{color:inherit;opacity:.45}" +
    ".leaf-ai-menu form button{display:flex;align-items:center;justify-content:center;width:1.6rem;height:1.6rem;flex-shrink:0;" +
    "border:0;border-radius:9999px;cursor:pointer;color:var(--color-primary,#3b82f6);" +
    "background:color-mix(in oklab,var(--color-primary,#3b82f6) 14%,transparent);transition:background .1s}" +
    ".leaf-ai-menu form button:hover{background:color-mix(in oklab,var(--color-primary,#3b82f6) 24%,transparent)}" +
    ".leaf-ai-menu [data-leaf-ai-run]{display:flex;align-items:center;gap:.55rem;width:100%;padding:.36rem .5rem;" +
    "border:0;border-radius:.42rem;background:transparent;color:inherit;text-align:left;font:inherit;line-height:1.25;cursor:pointer}" +
    ".leaf-ai-menu [data-leaf-ai-run]:hover,.leaf-ai-menu [data-leaf-ai-run]:focus-visible{outline:none;" +
    "background:color-mix(in oklab,var(--color-primary,#3b82f6) 13%,transparent)}" +
    ".leaf-ai-menu [data-part=badge]{display:inline-flex;align-items:center;justify-content:center;flex-shrink:0;" +
    "width:1.55rem;height:1.55rem;border-radius:.35rem;font-size:.66rem;font-weight:700;" +
    "background:color-mix(in oklab,var(--color-base-content,#1f2937) 7%,transparent);" +
    "color:color-mix(in oklab,var(--color-base-content,#1f2937) 80%,transparent)}" +
    ".leaf-ai-menu [data-leaf-ai-run]:hover [data-part=badge],.leaf-ai-menu [data-leaf-ai-run]:focus-visible [data-part=badge]{" +
    "background:color-mix(in oklab,var(--color-primary,#3b82f6) 18%,transparent);color:var(--color-primary,#3b82f6)}" +
    ".leaf-ai-menu [data-part=label]{flex:1;min-width:0;font-weight:500}" +
    ".leaf-ai-menu kbd{font:inherit;font-size:.7rem;opacity:.45;white-space:nowrap}" +
    "@media (hover:none){.leaf-ai-menu kbd{display:none}}" +
    ".leaf-ai-menu [data-part=sep]{height:1px;margin:.25rem .15rem;background:color-mix(in oklab,var(--color-base-content,#1f2937) 10%,transparent)}" +
    "::highlight(leaf-leaf_ai_check-spelling){text-decoration:underline wavy #dc2626;text-decoration-skip-ink:none;text-underline-offset:3px;background-color:rgba(220,38,38,.07)}" +
    "::highlight(leaf-leaf_ai_check-grammar),::highlight(leaf-leaf_ai_check-punctuation){text-decoration:underline wavy #2563eb;text-decoration-skip-ink:none;text-underline-offset:3px;background-color:rgba(37,99,235,.07)}" +
    "::highlight(leaf-leaf_ai_check-style){text-decoration:underline wavy #d97706;text-decoration-skip-ink:none;text-underline-offset:3px;background-color:rgba(217,119,6,.07)}" +
    // The card of an underline: Leaf's floating island (its link popover).
    ".leaf-ai-card{position:fixed;z-index:50;display:flex;flex-direction:column;gap:.3rem;" +
    "max-width:min(22rem,calc(100vw - 1rem));padding:.4rem .45rem .4rem .7rem;border-radius:1.1rem;" +
    "background:var(--color-base-200,#e5e7eb);color:var(--color-base-content,#1f2937);" +
    "border:1px solid var(--color-base-300,#d1d5db);" +
    "box-shadow:0 4px 16px rgba(0,0,0,.12),0 1px 4px rgba(0,0,0,.08);" +
    "font-size:.8125rem;line-height:1.25;animation:leaf-popover-in .15s ease-out}" +
    ".leaf-ai-card[data-short]{border-radius:9999px}" +
    ".leaf-ai-card [data-part=row]{display:flex;align-items:center;gap:.45rem;min-width:0}" +
    ".leaf-ai-card [data-part=kind]{width:.5rem;height:.5rem;border-radius:9999px;flex-shrink:0;background:#2563eb}" +
    ".leaf-ai-card [data-part=kind][data-kind=spelling]{background:#dc2626}" +
    ".leaf-ai-card [data-part=kind][data-kind=style]{background:#d97706}" +
    ".leaf-ai-card del{opacity:.5;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0}" +
    ".leaf-ai-card [data-part=arrow]{display:flex;opacity:.4;flex-shrink:0}" +
    ".leaf-ai-card button{font:inherit;border:none;cursor:pointer;display:flex;align-items:center;" +
    "transition:background .1s,color .1s}" +
    ".leaf-ai-card button[data-part=apply]{padding:.28rem .65rem;border-radius:9999px;font-weight:600;min-width:0;" +
    "overflow:hidden;text-overflow:ellipsis;white-space:nowrap;" +
    "color:var(--color-primary,#3b82f6);background:color-mix(in oklab,var(--color-primary,#3b82f6) 14%,transparent)}" +
    ".leaf-ai-card button[data-part=apply]:hover{background:color-mix(in oklab,var(--color-primary,#3b82f6) 24%,transparent)}" +
    ".leaf-ai-card [data-part=actions]{display:flex;align-items:center;margin-left:auto;padding:.125rem;border-radius:9999px;" +
    "background:color-mix(in oklab,var(--color-base-content,#1f2937) 8%,transparent)}" +
    ".leaf-ai-card button[data-part=ignore]{padding:.3rem;border-radius:9999px;background:none;" +
    "color:color-mix(in oklab,var(--color-base-content,#1f2937) 50%,transparent)}" +
    ".leaf-ai-card button[data-part=ignore]:hover{background:color-mix(in oklab,var(--color-base-content,#1f2937) 12%,transparent);" +
    "color:var(--color-base-content,#1f2937)}" +
    ".leaf-ai-card [data-part=reason]{font-size:.75rem;opacity:.65;padding:0 .4rem .1rem .95rem}" +
    "::highlight(leaf-leaf_ai_active-spelling){background-color:rgba(220,38,38,.22);text-decoration:underline wavy #dc2626;text-decoration-skip-ink:none;text-underline-offset:3px}" +
    "::highlight(leaf-leaf_ai_active-grammar),::highlight(leaf-leaf_ai_active-punctuation){background-color:rgba(37,99,235,.22);text-decoration:underline wavy #2563eb;text-decoration-skip-ink:none;text-underline-offset:3px}" +
    "::highlight(leaf-leaf_ai_active-style){background-color:rgba(217,119,6,.22);text-decoration:underline wavy #d97706;text-decoration-skip-ink:none;text-underline-offset:3px}" +
    "@keyframes leaf-popover-in{from{opacity:0;transform:translateY(6px) scale(.97)}to{opacity:1;transform:translateY(0) scale(1)}}";

  function ensureStyles() {
    if (document.getElementById("leaf-ai-styles")) return;
    var style = document.createElement("style");
    style.id = "leaf-ai-styles";
    var nonce = window.LeafHooks && window.LeafHooks.styleNonce;
    if (nonce) style.setAttribute("nonce", nonce);
    style.textContent = CSS;
    (document.head || document.documentElement).appendChild(style);
  }

  function setup(ctx) {
    var editor = ctx.editor;
    var state = { pending: {}, results: {}, menu: null, check: null, cache: {}, ignored: {}, card: null, seq: 0 };
    editors[editor.id] = state;

    function config() { return ctx.config() || {}; }
    function str(key) {
      var s = config().strings || {};
      return typeof s[key] === "string" && s[key] ? s[key] : DEFAULT_STRINGS[key];
    }
    function actions() {
      var list = config().actions;
      return Array.isArray(list) ? list.filter(function (a) { return a && typeof a.id === "string" && a.id; }) : [];
    }
    function find(id) {
      var list = actions();
      for (var i = 0; i < list.length; i++) if (list[i].id === id) return list[i];
      return null;
    }
    function emit(name, detail, cancelable) {
      var win = (editor.el.ownerDocument && editor.el.ownerDocument.defaultView) || window;
      if (typeof win.CustomEvent !== "function") return null;
      var ev = new win.CustomEvent(name, { bubbles: true, cancelable: !!cancelable, detail: detail });
      editor.el.dispatchEvent(ev);
      return ev;
    }

    // ---- running an action -------------------------------------------

    function run(actionId, opts) {
      var action = find(actionId);
      if (!action || editor.readonly()) return null;
      if (action.check) return check(action);
      var instruction =
        opts && typeof opts.instruction === "string" ? opts.instruction.trim().slice(0, MAX_INSTRUCTION) : "";
      if (action.ask && !instruction) return null;
      var id = null;
      var held = editor.hold({ onSettle: function (info) { settled(id, info); } });
      if (!held) {
        editor.note(null, str("nothing"));
        return null;
      }
      id = held.id;
      var timeout = typeof config().timeout === "number" ? config().timeout : 120000;
      var pending = (state.pending[id] = {
        action: action.id,
        original: held.markdown,
        instruction: action.ask ? instruction : null,
        timer: setTimeout(function () { drop(id, str("no_answer"), "timeout"); }, timeout)
      });
      editor.badge(id, "working", [
        { text: str("working") },
        { label: str("cancel"), onClick: function () { drop(id, null, "cancelled"); } }
      ]);

      var request = {
        id: id,
        action: action.id,
        markdown: held.markdown,
        before: held.before,
        after: held.after
      };
      if (action.ask) request.instruction = instruction;
      var detail = Object.assign({ editorId: editor.id }, request);
      var ev = emit("leaf-ai:request", detail, true);
      if (ev && ev.defaultPrevented) {
        pending.local = true;
      } else {
        ctx.push("request", request);
      }
      return id;
    }

    // The held passage settled: Leaf replaced it (applied, or refused as a
    // conflict) or let it go (a failure).
    function settled(id, info) {
      var pending = state.pending[id];
      if (!pending) return; // cancelled: already told
      clearTimeout(pending.timer);
      delete state.pending[id];
      var detail = { editorId: editor.id, id: id, action: pending.action, status: info.status };
      if (info.error) detail.error = info.error;
      if (info.status === "applied") {
        detail.result = markResult(info.start, info.replacement || "", pending.original);
      } else if (info.status === "conflict") {
        editor.note(info.el || null, str("conflict"));
      }
      emit("leaf-ai:settled", detail);
    }

    // Cancelled (the writer, or the page) or no answer in time.
    function drop(id, note, reason) {
      var pending = state.pending[id];
      if (!pending) return false;
      clearTimeout(pending.timer);
      delete state.pending[id];
      editor.release(id, note || undefined);
      if (!pending.local) ctx.push("cancel", { id: id });
      emit("leaf-ai:settled", { editorId: editor.id, id: id, action: pending.action, status: reason });
      return true;
    }

    function answer(id, markdown) {
      if (!state.pending[id] || typeof markdown !== "string") return false;
      return editor.replace(id, markdown);
    }

    function fail(id, message) {
      if (!state.pending[id]) return false;
      return editor.release(id, typeof message === "string" && message ? message : undefined);
    }

    // ---- an applied answer: Revert / Keep ----------------------------

    function markResult(start, replacement, original) {
      var m = null;
      m = editor.mark(start, replacement, { onDrop: function () { forget(m); } });
      if (!m) return null;
      state.results[m] = {
        original: original,
        timer: setTimeout(function () { forget(m); }, 60000)
      };
      editor.badge(m, "done", [
        { label: str("revert"), onClick: function () { revert(m); } },
        { label: str("keep"), onClick: function () { keep(m); } }
      ]);
      return m;
    }

    function forget(m) {
      var res = state.results[m];
      if (!res) return;
      clearTimeout(res.timer);
      delete state.results[m];
      editor.unmark(m);
    }

    function keep(m) {
      if (!state.results[m]) return false;
      forget(m);
      emit("leaf-ai:kept", { editorId: editor.id, result: m });
      return true;
    }

    function revert(m) {
      var res = state.results[m];
      if (!res) return false;
      clearTimeout(res.timer);
      delete state.results[m];
      editor.replace(m, res.original);
      emit("leaf-ai:reverted", { editorId: editor.id, result: m, markdown: res.original });
      return true;
    }

    // ---- a check: underlines with fixes -------------------------------

    function issueKey(text, issue) { return text + "\u0000" + issue.quote + "\u0000" + issue.replacement; }

    // Reads every paragraph; only the ones not checked in this text before
    // go to the server. Nothing is locked: the writer goes on.
    function check(action) {
      if (state.check) return null;
      // The browser draws the underlines, and Leaf 0.18 places them.
      if (typeof editor.decorate !== "function" || !(window.CSS && window.CSS.highlights && typeof window.Highlight === "function")) {
        editor.note(null, str("unsupported"));
        return null;
      }
      ensureStyles();
      closeCard();
      var surface = editor.surface();
      var blocks = editor.textBlocks();
      var total = blocks.reduce(function (n, b) { return n + b.text.length; }, 0);
      if (total > MAX_CHECK_TEXT) {
        editor.note(null, str("too_long"));
        return null;
      }
      var all = blocks.map(function (b) {
        return { block: b.block, text: b.text, el: surface ? surface.children[b.block] : null };
      });
      var toSend = all.filter(function (b) { return !state.cache[b.text]; });
      var id = "chk-" + ++state.seq;
      if (!toSend.length) {
        showIssues(all);
        return id;
      }
      var timeout = typeof config().timeout === "number" ? config().timeout : 120000;
      state.check = {
        id: id,
        all: all,
        sent: toSend,
        timer: setTimeout(function () {
          if (!state.check || state.check.id !== id) return;
          state.check = null;
          ctx.push("cancel", { id: id });
          editor.note(null, str("no_answer"));
        }, timeout)
      };
      editor.note(null, str("checking"));
      ctx.push("check", {
        id: id,
        action: action.id,
        blocks: toSend.map(function (b) { return { block: b.block, text: b.text }; })
      });
      return id;
    }

    function onIssues(id, issues) {
      var c = state.check;
      if (!c || c.id !== id) return;
      clearTimeout(c.timer);
      state.check = null;
      var byBlock = {};
      c.sent.forEach(function (b) { byBlock[b.block] = []; });
      (Array.isArray(issues) ? issues : []).forEach(function (issue) {
        if (!issue || typeof issue.quote !== "string" || typeof issue.replacement !== "string") return;
        if (byBlock[issue.block]) byBlock[issue.block].push(issue);
      });
      c.sent.forEach(function (b) { state.cache[b.text] = byBlock[b.block]; });
      showIssues(c.all);
    }

    // The underlines for every checked paragraph, from what is known of
    // its text, where each paragraph is now.
    function showIssues(all) {
      var surface = editor.surface();
      var items = [];
      all.forEach(function (b) {
        var issues = state.cache[b.text] || [];
        var index = b.el && b.el.isConnected && surface ? Array.prototype.indexOf.call(surface.children, b.el) : b.block;
        if (index < 0) return;
        issues.forEach(function (issue, n) {
          if (state.ignored[issueKey(b.text, issue)]) return;
          items.push({
            id: "i-" + index + "-" + n + "-" + state.seq,
            block: index,
            quote: issue.quote,
            kind: KINDS[issue.kind] ? issue.kind : "grammar",
            data: { replacement: issue.replacement, reason: issue.reason || "", kind: issue.kind, text: b.text }
          });
        });
      });
      var placed = editor.decorate(CHECK, items, {
        onClick: function (item, rect) { openCard(item, rect); },
        onDrop: function (item) { if (state.card && state.card.id === item.id) closeCard(); }
      });
      editor.note(null, placed ? str("issues_found").replace("%{count}", placed) : str("no_issues"));
      emit("leaf-ai:checked", { editorId: editor.id, count: placed });
    }

    function closeCard() {
      if (!state.card) return;
      editor.undecorate(ACTIVE);
      state.card.el.remove();
      document.removeEventListener("mousedown", state.card.outside, true);
      document.removeEventListener("keydown", state.card.escape, true);
      window.removeEventListener("scroll", state.card.close, true);
      state.card = null;
    }

    var ARROW = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" fill="currentColor" width="12" height="12"><path fill-rule="evenodd" d="M2 8a.75.75 0 0 1 .75-.75h8.69L8.22 4.03a.75.75 0 0 1 1.06-1.06l4.5 4.5a.75.75 0 0 1 0 1.06l-4.5 4.5a.75.75 0 0 1-1.06-1.06l3.22-3.22H2.75A.75.75 0 0 1 2 8Z" clip-rule="evenodd"/></svg>';
    var CROSS = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" fill="currentColor" width="13" height="13"><path d="M6.28 5.22a.75.75 0 0 0-1.06 1.06L6.94 8l-1.72 1.72a.75.75 0 1 0 1.06 1.06L8 9.06l1.72 1.72a.75.75 0 1 0 1.06-1.06L9.06 8l1.72-1.72a.75.75 0 0 0-1.06-1.06L8 6.94 6.28 5.22Z"/></svg>';

    // One pill: the kind's dot, the words struck out, the fix (pressing it
    // applies it) and a cross to ignore; the reason, when there is one,
    // under it.
    function openCard(item, rect) {
      closeCard();
      ensureStyles();
      var d = item.data || {};
      var card = document.createElement("div");
      card.className = "leaf-ai-card";
      card.setAttribute("role", "dialog");
      card.setAttribute("data-leaf-ai-card", item.id);
      editor.decorate(ACTIVE, [{ id: item.id, block: item.block, start: item.start, end: item.end, kind: item.kind }]);
      var row = document.createElement("div");
      row.setAttribute("data-part", "row");
      var kind = document.createElement("span");
      kind.setAttribute("data-part", "kind");
      kind.setAttribute("data-kind", item.kind);
      kind.title = str(item.kind) || item.kind;
      kind.setAttribute("aria-label", kind.title);
      var del = document.createElement("del");
      del.textContent = item.text;
      var arrow = document.createElement("span");
      arrow.setAttribute("data-part", "arrow");
      arrow.innerHTML = ARROW;
      var apply = document.createElement("button");
      apply.type = "button";
      apply.setAttribute("data-part", "apply");
      apply.title = str("apply");
      apply.textContent = d.replacement === "" ? str("remove") : d.replacement;
      var actions = document.createElement("span");
      actions.setAttribute("data-part", "actions");
      var ignore = document.createElement("button");
      ignore.type = "button";
      ignore.setAttribute("data-part", "ignore");
      ignore.title = str("ignore");
      ignore.setAttribute("aria-label", str("ignore"));
      ignore.innerHTML = CROSS;
      actions.appendChild(ignore);
      [apply, ignore].forEach(function (b) {
        b.addEventListener("mousedown", function (e) { e.preventDefault(); });
      });
      apply.addEventListener("click", function () {
        closeCard();
        editor.replaceDecorated(CHECK, item.id, d.replacement);
      });
      ignore.addEventListener("click", function () {
        closeCard();
        state.ignored[issueKey(d.text, { quote: item.text, replacement: d.replacement })] = true;
        editor.undecorate(CHECK, item.id);
      });
      row.appendChild(kind);
      row.appendChild(del);
      row.appendChild(arrow);
      row.appendChild(apply);
      row.appendChild(actions);
      card.appendChild(row);
      if (d.reason) {
        var why = document.createElement("div");
        why.setAttribute("data-part", "reason");
        why.textContent = d.reason;
        card.appendChild(why);
      } else {
        card.setAttribute("data-short", "");
      }
      document.body.appendChild(card);
      var vw = window.innerWidth || document.documentElement.clientWidth || 0;
      var vh = window.innerHeight || document.documentElement.clientHeight || 0;
      var top = rect.bottom + 8;
      if (vh && top + card.offsetHeight > vh - 4) top = Math.max(4, rect.top - card.offsetHeight - 6);
      card.style.top = top + "px";
      card.style.left = Math.max(4, Math.min(rect.left, vw - card.offsetWidth - 4)) + "px";
      var outside = function (e) { if (!card.contains(e.target)) closeCard(); };
      var escape = function (e) {
        if (e.key === "Escape") {
          e.preventDefault();
          e.stopPropagation();
          closeCard();
        }
      };
      // Opened by the very press that would close it: listen from the next
      // turn on.
      setTimeout(function () {
        if (!state.card || state.card.el !== card) return;
        document.addEventListener("mousedown", outside, true);
        document.addEventListener("keydown", escape, true);
        window.addEventListener("scroll", closeCard, true);
      }, 0);
      state.card = { el: card, id: item.id, outside: outside, escape: escape, close: closeCard };
    }

    // ---- the menu ----------------------------------------------------

    function closeMenu() {
      if (!state.menu) return;
      state.menu.el.remove();
      document.removeEventListener("mousedown", state.menu.outside, true);
      document.removeEventListener("keydown", state.menu.escape, true);
      state.menu = null;
    }

    var SVG = function (d) {
      return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" fill="currentColor" width="14" height="14">' + d + "</svg>";
    };
    // A badge per known action; any other shows its label's first letter.
    var ICONS = {
      fix: SVG('<path fill-rule="evenodd" d="M12.416 3.376a.75.75 0 0 1 .208 1.04l-5 7.5a.75.75 0 0 1-1.154.114l-3-3a.75.75 0 0 1 1.06-1.06l2.353 2.353 4.493-6.74a.75.75 0 0 1 1.04-.207Z" clip-rule="evenodd"/>'),
      improve: SVG('<path d="M7.53 1.282a.5.5 0 0 1 .94 0l.478 1.306a7.492 7.492 0 0 0 4.464 4.464l1.305.478a.5.5 0 0 1 0 .94l-1.305.478a7.492 7.492 0 0 0-4.464 4.464l-.478 1.305a.5.5 0 0 1-.94 0l-.478-1.305a7.492 7.492 0 0 0-4.464-4.464L1.282 8.47a.5.5 0 0 1 0-.94l1.306-.478a7.492 7.492 0 0 0 4.464-4.464L7.53 1.282Z"/>'),
      shorter: SVG('<path fill-rule="evenodd" d="M2 4.75A.75.75 0 0 1 2.75 4h10.5a.75.75 0 0 1 0 1.5H2.75A.75.75 0 0 1 2 4.75Zm0 3.5A.75.75 0 0 1 2.75 7.5h10.5a.75.75 0 0 1 0 1.5H2.75A.75.75 0 0 1 2 8.25Zm0 3.5a.75.75 0 0 1 .75-.75h5.5a.75.75 0 0 1 0 1.5h-5.5a.75.75 0 0 1-.75-.75Z" clip-rule="evenodd"/>'),
      formal: SVG('<path fill-rule="evenodd" d="M6 3.5A1.5 1.5 0 0 1 7.5 2h1A1.5 1.5 0 0 1 10 3.5V4h2.5A1.5 1.5 0 0 1 14 5.5v6a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 2 11.5v-6A1.5 1.5 0 0 1 3.5 4H6v-.5Zm2.5 0V4h-1v-.5h1Z" clip-rule="evenodd"/>')
    };
    var SPARK = SVG('<path d="M7.53 1.282a.5.5 0 0 1 .94 0l.478 1.306a7.492 7.492 0 0 0 4.464 4.464l1.305.478a.5.5 0 0 1 0 .94l-1.305.478a7.492 7.492 0 0 0-4.464 4.464l-.478 1.305a.5.5 0 0 1-.94 0l-.478-1.305a7.492 7.492 0 0 0-4.464-4.464L1.282 8.47a.5.5 0 0 1 0-.94l1.306-.478a7.492 7.492 0 0 0 4.464-4.464L7.53 1.282Z"/>');
    var SEND = SVG('<path d="M8 13.25a.75.75 0 0 1-.75-.75V5.56L4.78 8.03a.75.75 0 0 1-1.06-1.06l3.75-3.75a.75.75 0 0 1 1.06 0l3.75 3.75a.75.75 0 1 1-1.06 1.06L8.75 5.56v6.94a.75.75 0 0 1-.75.75Z"/>');

    function badgeFor(action) {
      var badge = document.createElement("span");
      badge.setAttribute("data-part", "badge");
      if (action.check) badge.textContent = "Abc";
      else if (ICONS[action.id]) badge.innerHTML = ICONS[action.id];
      else badge.textContent = (action.label || action.id || "?").trim().charAt(0).toUpperCase();
      return badge;
    }

    // The key of the shortcut, as the menu shows it.
    function shortcutLabel() {
      var key = config().shortcut;
      if (typeof key !== "string" || !key) return null;
      var mac = /Mac|iPhone|iPad/.test((navigator && navigator.platform) || "");
      return (mac ? "⌘" : "Ctrl ") + key.toUpperCase();
    }

    function openMenu(anchor, focusAsk) {
      closeMenu();
      ensureStyles();
      var menu = document.createElement("div");
      menu.className = "leaf-ai-menu";
      menu.setAttribute("role", "menu");
      menu.setAttribute("data-leaf-ai-menu-for", editor.id);
      var askInput = null;
      var listed = actions().filter(function (a) { return a.menu !== false; });
      var first = actions().filter(function (a) { return !a.ask && !a.check; })[0];
      var keyLabel = shortcutLabel();
      // The ask box heads the menu, like the slash menu's search.
      listed.filter(function (a) { return a.ask; }).slice(0, 1).forEach(function (action) {
        var form = document.createElement("form");
        var spark = document.createElement("span");
        spark.setAttribute("data-part", "spark");
        spark.innerHTML = SPARK;
        var input = document.createElement("input");
        input.type = "text";
        input.maxLength = MAX_INSTRUCTION;
        input.placeholder = action.label && action.label !== action.id ? action.label : str("ask_placeholder");
        input.setAttribute("aria-label", str("ask_placeholder"));
        var send = document.createElement("button");
        send.type = "submit";
        send.title = str("send");
        send.setAttribute("aria-label", str("send"));
        send.innerHTML = SEND;
        form.appendChild(spark);
        form.appendChild(input);
        form.appendChild(send);
        form.addEventListener("submit", function (e) {
          e.preventDefault();
          var text = input.value.trim();
          if (!text) return;
          closeMenu();
          run(action.id, { instruction: text });
        });
        menu.appendChild(form);
        askInput = input;
      });
      var edits = listed.filter(function (a) { return !a.ask && !a.check; });
      var checks = listed.filter(function (a) { return a.check; });
      var addItem = function (action) {
        var b = document.createElement("button");
        b.type = "button";
        b.setAttribute("role", "menuitem");
        b.setAttribute("data-leaf-ai-run", action.id);
        b.appendChild(badgeFor(action));
        var label = document.createElement("span");
        label.setAttribute("data-part", "label");
        label.textContent = action.label || action.id;
        b.appendChild(label);
        if (keyLabel && first && action.id === first.id) {
          var kbd = document.createElement("kbd");
          kbd.textContent = keyLabel;
          b.appendChild(kbd);
        }
        // The writer's selection stays in the editor.
        b.addEventListener("mousedown", function (e) { e.preventDefault(); });
        b.addEventListener("click", function (e) {
          e.preventDefault();
          closeMenu();
          run(action.id);
        });
        menu.appendChild(b);
      };
      edits.forEach(addItem);
      if (edits.length && checks.length) {
        var sep = document.createElement("div");
        sep.setAttribute("data-part", "sep");
        menu.appendChild(sep);
      }
      checks.forEach(addItem);
      // Up and down move between the items (and the ask box).
      menu.addEventListener("keydown", function (e) {
        if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
        var stops = Array.prototype.slice.call(menu.querySelectorAll("input, [data-leaf-ai-run]"));
        if (!stops.length) return;
        e.preventDefault();
        var at = stops.indexOf(document.activeElement);
        var next = e.key === "ArrowDown" ? at + 1 : at - 1;
        stops[(next + stops.length) % stops.length].focus();
      });
      document.body.appendChild(menu);
      var r = anchor.getBoundingClientRect();
      var vw = window.innerWidth || document.documentElement.clientWidth || 0;
      menu.style.top = r.bottom + 4 + "px";
      menu.style.left = Math.max(4, Math.min(r.left, vw - menu.offsetWidth - 4)) + "px";

      var outside = function (e) {
        if (!menu.contains(e.target) && !anchor.contains(e.target)) closeMenu();
      };
      var escape = function (e) {
        if (e.key === "Escape") {
          e.preventDefault();
          e.stopPropagation();
          closeMenu();
        }
      };
      document.addEventListener("mousedown", outside, true);
      document.addEventListener("keydown", escape, true);
      state.menu = { el: menu, anchor: anchor, outside: outside, escape: escape };
      if (focusAsk && askInput) askInput.focus();
    }

    // ---- the keyboard shortcut ---------------------------------------

    var surface = editor.surface();
    var shortcut = function (e) {
      var key = config().shortcut;
      if (typeof key !== "string" || !key) return;
      if ((e.ctrlKey || e.metaKey) && !e.altKey && !e.shiftKey && (e.key || "").toLowerCase() === key.toLowerCase()) {
        var first = actions().filter(function (a) { return !a.ask && !a.check; })[0];
        if (!first) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        run(first.id);
      }
    };
    if (surface) surface.addEventListener("keydown", shortcut, true);

    state.api = {
      actions: function () {
        return actions().map(function (a) { return { id: a.id, label: a.label || a.id, ask: !!a.ask }; });
      },
      run: function (action, opts) { return run(action, opts); },
      answer: answer,
      fail: fail,
      cancel: function (id) { return drop(id, null, "cancelled"); },
      pending: function () {
        return Object.keys(state.pending).map(function (id) {
          var p = state.pending[id];
          return { id: id, action: p.action, markdown: p.original, instruction: p.instruction };
        });
      },
      revert: revert,
      keep: keep,
      // The underlines of the last check: [{id, text, kind, replacement, reason}].
      issues: function () {
        return editor.decorations(CHECK).map(function (d) {
          return { id: d.id, text: d.text, kind: d.kind, replacement: d.data.replacement, reason: d.data.reason };
        });
      },
      clearIssues: function () { closeCard(); return editor.undecorate(CHECK); }
    };

    return {
      action: function (_id, data, button) {
        if (!data) return;
        if (data.menu) {
          if (state.menu && state.menu.anchor === button) closeMenu();
          else openMenu(button, false);
          return;
        }
        var action = find(data.action);
        if (!action) return;
        if (action.ask) openMenu(button, true);
        else run(action.id);
      },
      server: function (event, payload) {
        payload = payload || {};
        if (event === "answer") answer(payload.id, payload.markdown);
        else if (event === "issues") onIssues(payload.id, payload.issues);
        else if (event === "fail" && state.check && state.check.id === payload.id) {
          clearTimeout(state.check.timer);
          state.check = null;
          if (payload.message) editor.note(null, payload.message);
        } else if (event === "fail") fail(payload.id, payload.message);
        else if (event === "run") run(payload.action, { instruction: payload.instruction });
      },
      destroy: function () {
        closeMenu();
        closeCard();
        if (state.check) clearTimeout(state.check.timer);
        editor.undecorate(CHECK);
        if (surface) surface.removeEventListener("keydown", shortcut, true);
        Object.keys(state.pending).forEach(function (id) { clearTimeout(state.pending[id].timer); });
        Object.keys(state.results).forEach(function (id) { clearTimeout(state.results[id].timer); });
        state.pending = {};
        state.results = {};
        if (editors[editor.id] === state) delete editors[editor.id];
      }
    };
  }

  window.LeafAI = window.LeafAI || {};
  window.LeafAI.editor = function (id) {
    var state = editors[id];
    return state ? state.api : null;
  };

  window.LeafHooks = window.LeafHooks || {};
  if (typeof window.LeafHooks.plugin === "function") {
    window.LeafHooks.plugin(NAME, setup);
  } else {
    (window.LeafHooks.pendingPlugins = window.LeafHooks.pendingPlugins || []).push([NAME, setup]);
  }
})();
