# Changelog

## 0.2.0 — 2026-12-29

Simpler to set up: the actions and the model are configured once, one
call puts the helper on an editor, and a forgotten `allow:` no longer
opens paid calls to everyone.

### Added

- **Configuration.** `config :leaf_ai, actions: …, connector: …` sets the
  defaults for every page: `LeafAI.plugins()`, `LeafAI.editor_attrs/2` and
  `LeafAI.handle/2` use them when no `actions:` / `connector:` is given, so
  the menu and the server can no longer disagree about the actions.
- **`LeafAI.editor_attrs(allowed?, opts)`**: the editor's `plugins` and
  `toolbar_extra` in one map to spread on it, with the menu button and a
  button for each action kept off the menu (its options from the action's
  `button:` key). With `allowed?` not true it gives nothing, keeping the
  editor's own plugins and buttons.
- **`scope:` and `user_uuid:` on `handle/2`**: the person asking, put on
  the request (`LeafAI.Request.user_uuid`). `LeafAI.Connector.PhoenixKitAI`
  passes it to phoenix_kit_ai, so each call counts against that person's
  limits and shows in the usage log.
- `LeafAI.handle/1`.
- README: setup in three steps, an editor in a LiveComponent, and a
  PhoenixKit section.

### Changed

- **`handle/2` refuses a request without `allow: true`**, and logs a
  warning when `allow:` was left out. It used to run it: hiding the
  buttons doesn't stop a request sent by hand, so a page that forgot
  `allow:` let anyone make paid calls. Add `allow: true` (or your rule) to
  every `LeafAI.handle` call.
- No connector (none given, none configured) fails the request with a
  message to the writer and an error in the log, instead of crashing the
  request's process.

## 0.1.0 — 2026-12-28

First release: the AI writing helper as a Leaf plugin (needs Leaf 0.18).

- Actions on the writer's paragraph, held while the model works, the
  answer applied as one undo step with Revert / Keep.
- A menu button, a button per action, Ctrl+J, an "ask" box for the
  writer's own instruction, and `LeafAI.run/3` / `LeafAI.editor(id).run`
  for a host's own UI.
- Connectors: any OpenAI-compatible API, phoenix_kit_ai endpoints, or a
  function of your own.
- A grammar check: an action with `check: true` (in the default actions as
  "Check grammar") reads the whole text without locking anything and
  underlines spelling, grammar, punctuation and wrong-word problems. A press
  on one shows the fix and why, with Apply (one undo step, formatting kept)
  and Ignore. A check again sends only the paragraphs changed since; a long
  text is asked in parts. `LeafAI.editor(id).issues()` / `clearIssues()`
  and a `leaf-ai:checked` event for a page's own UI.
