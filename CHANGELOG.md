# Changelog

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
