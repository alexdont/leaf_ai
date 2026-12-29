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
    {:leaf_ai, "~> 0.1"}
  ]
end
```

Load the plugin script after Leaf's, in `assets/js/app.js`:

```js
import "../../deps/leaf/priv/static/assets/leaf.js"
import "../../deps/leaf_ai/priv/static/assets/leaf_ai.js"
```

## Use

Name the plugin on the editor, with your actions, and put its buttons on the
toolbar. Show it only to people who may use it.

```heex
<.leaf_editor
  id="notes"
  content={@md}
  plugins={if @can_use_ai, do: LeafAI.plugins(@ai_actions), else: %{}}
  toolbar_extra={if @can_use_ai, do: [LeafAI.menu_button(), LeafAI.button("german", label: "DE")], else: []}
/>
```

```elixir
@ai_actions LeafAI.default_actions() ++
  [%{id: "german", label: "German", instruction: "Translate it into German.", menu: false}]

def handle_info({:leaf_plugin, %{plugin: "leaf_ai"} = message}, socket) do
  LeafAI.handle(message,
    actions: @ai_actions,
    allow: socket.assigns.can_use_ai,
    connector:
      {LeafAI.Connector.OpenAI,
       base_url: "https://openrouter.ai/api/v1",
       api_key: {:env, "OPENROUTER_API_KEY"},
       model: "openai/gpt-4o-mini"}
  )

  {:noreply, socket}
end
```

### Actions

Each action has an `:id`, a `:label` for the menu (translate it yourself)
and an `:instruction` for the model. Instructions stay on the server: the
browser only ever names an action. An action with `ask: true` takes the
writer's own instruction instead (the menu shows a box for it); `menu:
false` keeps an action off the menu, for a toolbar button of its own.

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
  endpoint: "Writing helper"}`. The model and key are set up by an admin in
  phoenix_kit_ai, and every call goes through its budget, limits and usage
  log. LeafAI does not depend on phoenix_kit_ai.
- A function `fn request, messages -> {:ok, markdown} | {:error, message} end`,
  or your own module implementing `LeafAI.Connector`.

### With PhoenixKit

A PhoenixKit app already loads Leaf's script, so of the installation it
needs the dep and the `leaf_ai.js` import only (before or after Leaf's,
either works). An admin adds an endpoint in phoenix_kit_ai (provider key and
model); the page names it and says who is asking:

```elixir
alias PhoenixKit.Users.Auth.Scope

def handle_info({:leaf_plugin, %{plugin: "leaf_ai"} = message}, socket) do
  scope = socket.assigns.phoenix_kit_current_scope

  LeafAI.handle(message,
    actions: @ai_actions,
    allow: Scope.has_role?(scope, "Admin"),
    connector:
      {LeafAI.Connector.PhoenixKitAI,
       endpoint: "Writing helper", user_uuid: Scope.user_uuid(scope)}
  )

  {:noreply, socket}
end
```

The editor is the one in [Use](#use). `user_uuid` puts the call on that
person in phoenix_kit_ai's limits and usage log; `allow:` is whatever rule
your app has for who may spend on AI.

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
