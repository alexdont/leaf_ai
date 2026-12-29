# LeafAI

An AI writing helper for the [Leaf](https://hex.pm/packages/leaf) editor.

The writer puts the caret in a paragraph (or selects a few) and picks an
action. The paragraph is held, locked and shimmering, while the model
works; the writer keeps typing on a fresh line below. The answer replaces
the paragraph as one undo step, with **Revert** and **Keep** under it.

LeafAI is a Leaf plugin. Leaf holds the passage; LeafAI decides what to ask,
asks a model through a connector, and puts the answer in. It works with any
OpenAI-compatible API, or with an endpoint set up in
[phoenix_kit_ai](https://hex.pm/packages/phoenix_kit_ai).

## Installation

```elixir
def deps do
  [
    {:leaf, "~> 0.18"},
    {:leaf_ai, "~> 0.2"}
  ]
end
```

Load the plugin script in `assets/js/app.js`, before or after Leaf's:

```js
import "../../deps/leaf/priv/static/assets/leaf.js"
import "../../deps/leaf_ai/priv/static/assets/leaf_ai.js"
```

A PhoenixKit app already loads Leaf's script: it needs the second line only.
If the script is missing, the editor has no AI buttons, and Leaf says why
in the browser console.

## Setup

**1. Configure** the actions and the model once, in `config/config.exs`:

```elixir
config :leaf_ai,
  actions:
    LeafAI.default_actions() ++
      [%{id: "german", label: "Translate to German", instruction: "Translate it into German.",
         menu: false, button: [label: "DE"]}],
  connector:
    {LeafAI.Connector.OpenAI,
     base_url: "https://openrouter.ai/api/v1",
     api_key: {:env, "OPENROUTER_API_KEY"},
     model: "openai/gpt-4o-mini"}
```

Both are optional: without `actions` the defaults are used, and a page can
pass its own `actions:` and `connector:` instead.

**2. Put it on the editor**, for the people who may use it:

```heex
<.leaf_editor id="notes" content={@md} {LeafAI.editor_attrs(@can_use_ai)} />
```

`editor_attrs/2` gives the editor its `plugins` and `toolbar_extra`: the
menu button and a button for each action kept off the menu. With
`@can_use_ai` false it gives nothing. An editor with plugins or buttons of
its own passes them in (`plugins:`, `toolbar_extra:`).

**3. Answer** in the LiveView:

```elixir
def handle_info({:leaf_plugin, %{plugin: "leaf_ai"} = message}, socket) do
  LeafAI.handle(message, allow: socket.assigns.can_use_ai)
  {:noreply, socket}
end
```

`allow:` is required. Every action is a paid call, and hiding the buttons
doesn't stop a request sent by hand, so a request without `allow: true` is
refused (and the log says why).

### In a LiveComponent

An editor in a component that notifies it (`notify={{__MODULE__, @id}}`)
gets the message in `update/2` instead:

```elixir
def update(%{leaf: {:leaf_plugin, %{plugin: "leaf_ai"} = message}}, socket) do
  LeafAI.handle(message, allow: socket.assigns.can_use_ai)
  {:ok, socket}
end
```

### With PhoenixKit

An admin adds an endpoint in phoenix_kit_ai (provider key and model), and
the config names it:

```elixir
config :leaf_ai, connector: {LeafAI.Connector.PhoenixKitAI, endpoint: "Writing helper"}
```

The handler also says who is asking, so the call counts against that
person's limits and shows in phoenix_kit_ai's usage log:

```elixir
LeafAI.handle(message,
  allow: socket.assigns.can_use_ai,
  scope: socket.assigns.phoenix_kit_current_scope
)
```

The key never reaches your code or the browser. Who may use the helper
(`@can_use_ai`) is your app's rule: phoenix_kit_ai's own permission is for
managing endpoints, not for using them.

### Actions

Each action has an `:id`, a `:label` for the menu (translate it yourself)
and an `:instruction` for the model. Instructions stay on the server: the
browser only ever names an action. An action with `ask: true` takes the
writer's own instruction instead (the menu shows a box for it); `menu:
false` keeps an action off the menu, for a toolbar button of its own
(`editor_attrs/2` draws it; `button: [label: "DE"]` sets its options).

### Grammar check

An action with `check: true` proofreads instead (the default actions have
one, "Check grammar"). The whole text is read and nothing is locked, so
the writer goes on typing. What the model finds is underlined: red for
spelling, blue for grammar and punctuation, amber for style. A press on an
underline shows the fix and the reason, with **Apply** (one undo step,
formatting kept) and **Ignore**. Editing the words takes their underline
away. A check again sends only the paragraphs changed since, and a long
text goes to the model in parts. An `:instruction` on a check action is
added to the proofreading prompt (`"Use British spelling."`), and
`check_system:` in `handle/2`'s options replaces the prompt itself.

The underlines use the CSS Custom Highlight API (current Chrome, Edge,
Safari and Firefox); an older browser is told it can't show them, and nothing is sent.

### Connectors

- `LeafAI.Connector.OpenAI`: OpenAI, OpenRouter, Groq, Mistral, a local
  model (Ollama, LM Studio, vLLM). The key comes from your config,
  `{:env, "NAME"}` reads it on each call.
- `LeafAI.Connector.PhoenixKitAI`: `{LeafAI.Connector.PhoenixKitAI,
  endpoint: "Writing helper"}` (the endpoint's name or uuid). The model and
  key are set up by an admin in phoenix_kit_ai, and every call goes through
  its budget, limits and usage log. LeafAI does not depend on phoenix_kit_ai.
- A function `fn request, messages -> {:ok, markdown} | {:error, message} end`,
  or your own module implementing `LeafAI.Connector`.

### What leaves the page, and what is kept

Every action sends the writer's text to the model's provider: the
paragraph (or selected blocks) with some text around it for an edit, and
every paragraph that changed for a grammar check. LeafAI itself keeps
nothing: no text is logged or stored.

**phoenix_kit_ai keeps a copy.** Its usage log stores each request and
answer in full, so with `LeafAI.Connector.PhoenixKitAI` what people write
(for a grammar check, most of the document) is saved in your database,
next to the call's tokens and cost. Tell your writers if that matters
for them, and clear the log as your policy needs. The OpenAI connector
and your own functions store nothing unless you make them.

### Your own UI

A prompt box, a command palette or a shortcut of your own can run an
action on the paragraph the writer was last in: `LeafAI.run(editor_id,
"ask", "Make it a list")` from the LiveView, or
`LeafAI.editor(id).run("ask", {instruction})` in the browser. The browser
API also has `actions()`, `pending()`, `cancel(id)`, `revert(id)` and
`keep(id)`, `issues()` and `clearIssues()`, and the editor's element gets
`leaf-ai:request` (cancelable: answer in the page with `answer(id,
markdown)` or `fail(id, message)`), `leaf-ai:settled` and
`leaf-ai:checked` events.

## License

MIT
