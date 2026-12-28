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
    send: "Send"
  };

  // The editors running the plugin, by id: their plugin state.
  var editors = {};

  var CSS =
    ".leaf-ai-menu{position:fixed;z-index:50;min-width:13rem;max-width:20rem;padding:.25rem;" +
    "border-radius:.5rem;border:1px solid var(--color-base-300,#e5e7eb);" +
    "background:var(--color-base-100,#fff);color:var(--color-base-content,#1f2937);" +
    "box-shadow:0 8px 24px rgba(0,0,0,.12);font:400 .875rem/1.25 ui-sans-serif,system-ui,sans-serif}" +
    ".leaf-ai-menu button{display:block;width:100%;text-align:left;padding:.4rem .6rem;border:0;" +
    "border-radius:.375rem;background:transparent;color:inherit;font:inherit;cursor:pointer}" +
    ".leaf-ai-menu button:hover,.leaf-ai-menu button:focus-visible{background:var(--color-base-200,#f3f4f6);outline:none}" +
    ".leaf-ai-menu form{display:flex;gap:.25rem;padding:.25rem}" +
    ".leaf-ai-menu input{flex:1;min-width:0;padding:.35rem .5rem;border-radius:.375rem;" +
    "border:1px solid var(--color-base-300,#d1d5db);background:transparent;color:inherit;font:inherit}" +
    ".leaf-ai-menu form button{width:auto;flex:none;background:#7c3aed;color:#fff}" +
    ".leaf-ai-menu form button:hover{background:#6d28d9}";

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
    var state = { pending: {}, results: {}, menu: null };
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

    // ---- the menu ----------------------------------------------------

    function closeMenu() {
      if (!state.menu) return;
      state.menu.el.remove();
      document.removeEventListener("mousedown", state.menu.outside, true);
      document.removeEventListener("keydown", state.menu.escape, true);
      state.menu = null;
    }

    function openMenu(anchor, focusAsk) {
      closeMenu();
      ensureStyles();
      var menu = document.createElement("div");
      menu.className = "leaf-ai-menu";
      menu.setAttribute("role", "menu");
      menu.setAttribute("data-leaf-ai-menu-for", editor.id);
      var askInput = null;
      actions().forEach(function (action) {
        if (action.menu === false) return;
        if (action.ask) {
          var form = document.createElement("form");
          var input = document.createElement("input");
          input.type = "text";
          input.maxLength = MAX_INSTRUCTION;
          input.placeholder = action.label && action.label !== action.id ? action.label : str("ask_placeholder");
          input.setAttribute("aria-label", str("ask_placeholder"));
          var send = document.createElement("button");
          send.type = "submit";
          send.textContent = str("send");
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
          return;
        }
        var b = document.createElement("button");
        b.type = "button";
        b.setAttribute("role", "menuitem");
        b.setAttribute("data-leaf-ai-run", action.id);
        b.textContent = action.label || action.id;
        // The writer's selection stays in the editor.
        b.addEventListener("mousedown", function (e) { e.preventDefault(); });
        b.addEventListener("click", function (e) {
          e.preventDefault();
          closeMenu();
          run(action.id);
        });
        menu.appendChild(b);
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
        var first = actions().filter(function (a) { return !a.ask; })[0];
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
      keep: keep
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
        else if (event === "fail") fail(payload.id, payload.message);
        else if (event === "run") run(payload.action, { instruction: payload.instruction });
      },
      destroy: function () {
        closeMenu();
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
