# Changelog

## 0.1.0 — unreleased

First release: the AI writing helper as a Leaf plugin (needs Leaf 0.18).

- Actions on the writer's paragraph, held while the model works, the
  answer applied as one undo step with Revert / Keep.
- A menu button, a button per action, Ctrl+J, an "ask" box for the
  writer's own instruction, and `LeafAI.run/3` / `LeafAI.editor(id).run`
  for a host's own UI.
- Connectors: any OpenAI-compatible API, phoenix_kit_ai endpoints, or a
  function of your own.
