defmodule LeafAI do
  @moduledoc """
  An AI writing helper for the [Leaf](https://hex.pm/packages/leaf) editor.

  The writer puts the caret in a paragraph (or selects several) and picks an
  action: the paragraph is held (locked, shimmering) while the model works,
  the writer keeps typing on a fresh line below, and the answer replaces it
  as one undo step, with **Revert** and **Keep** under it.

  LeafAI is a Leaf plugin: Leaf holds the passage, LeafAI decides what to
  ask, asks a model through a connector and puts the answer in.

  ## Setup

  1. Load the plugin script after Leaf's, in `assets/js/app.js`:

         import "../../deps/leaf/priv/static/assets/leaf.js"
         import "../../deps/leaf_ai/priv/static/assets/leaf_ai.js"

  2. Name the plugin on the editor, with your actions, and put its buttons
     on the toolbar:

         <.leaf_editor
           id="notes"
           content={@md}
           plugins={LeafAI.plugins(@ai_actions)}
           toolbar_extra={[LeafAI.menu_button(), LeafAI.button("fix", label: "Fix")]}
         />

     where `@ai_actions` is `LeafAI.default_actions()` or your own list.

  3. Answer in the LiveView:

         def handle_info({:leaf_plugin, %{plugin: "leaf_ai"} = message}, socket) do
           LeafAI.handle(message,
             actions: socket.assigns.ai_actions,
             connector: {LeafAI.Connector.OpenAI, api_key: {:env, "OPENAI_API_KEY"}, model: "gpt-4o-mini"}
           )

           {:noreply, socket}
         end

  Only show the plugin to people who may use it: an editor without the
  plugin never sends a request, and `handle/2` takes `allow: false` for a
  person who lost the right since the page loaded.

  ## Actions

  An action is a map: `:id`, `:label` (shown in the menu; translate it
  yourself) and `:instruction` (what the model is asked to do, never shown
  and never taken from the browser). An action with `ask: true` takes its
  instruction from the writer instead: the menu shows a box for it, and
  your own UI can send one with `LeafAI.run/3` or, in the browser,
  `LeafAI.run(editorId, "ask", {instruction})`. `menu: false` keeps an
  action out of the menu (a toolbar button only).

  An action with `check: true` proofreads instead: the whole text is read
  (nothing is locked), and the spelling, grammar, punctuation and wrong-word
  problems the model finds are underlined. Pressing one shows the fix and
  why, with **Apply** (one undo step, formatting kept) and **Ignore**. A
  check again sends only the paragraphs changed since. Its `:instruction`,
  when given, is added to the proofreading prompt ("Use British spelling").
  The underlines need a browser with the CSS Custom Highlight API (current
  Chrome, Edge, Safari and Firefox).

  ## Connectors

  A connector turns the request into the model's answer:

    * `LeafAI.Connector.OpenAI` — any OpenAI-compatible chat completions
      API (OpenAI, OpenRouter, a local model), with a key from your config.
    * `LeafAI.Connector.PhoenixKitAI` — an endpoint set up in phoenix_kit_ai,
      with its key, budget, limits and usage log.
    * a function `fn request, messages -> {:ok, markdown} | {:error, message} end`,
      or a module of your own implementing `LeafAI.Connector`.

  ## In the browser

  `window.LeafAI.editor(id)` has `actions()`, `run(action, {instruction})`,
  `pending()`, `cancel(id)`, `revert(id)` and `keep(id)`. The editor's
  element gets `leaf-ai:request` (cancelable: a page that calls
  `preventDefault()` answers itself with `answer(id, markdown)` or
  `fail(id, message)`) and `leaf-ai:settled` events.
  """

  alias LeafAI.Request
  alias LeafAI.Runner

  @plugin "leaf_ai"

  @max_instruction 2000

  @default_actions [
    %{
      id: "fix",
      label: "Fix spelling & grammar",
      instruction: "Correct the spelling and grammar. Change nothing else."
    },
    %{
      id: "improve",
      label: "Improve writing",
      instruction: "Improve the writing: clearer and more natural, with the same meaning."
    },
    %{
      id: "shorter",
      label: "Make shorter",
      instruction: "Make it shorter, keeping what matters."
    },
    %{
      id: "formal",
      label: "More formal",
      instruction: "Rewrite it in a more formal tone."
    },
    %{id: "check", label: "Check grammar", check: true},
    %{id: "ask", label: "Ask AI…", ask: true}
  ]

  @default_strings %{
    "menu" => "AI",
    "working" => "Working…",
    "cancel" => "Cancel",
    "revert" => "Revert",
    "keep" => "Keep",
    "no_answer" => "No answer came back.",
    "conflict" => "The text changed, so the answer was not applied.",
    "nothing" => "Put the cursor in a paragraph first.",
    "ask_placeholder" => "Tell the AI what to do",
    "send" => "Send",
    "checking" => "Checking…",
    "no_issues" => "No problems found.",
    "issues_found" => "%{count} to look at.",
    "too_long" => "The text is too long to check at once.",
    "unsupported" => "This browser can't show the underlines of a check.",
    "apply" => "Apply",
    "ignore" => "Ignore",
    "remove" => "Remove",
    "spelling" => "Spelling",
    "grammar" => "Grammar",
    "punctuation" => "Punctuation",
    "style" => "Style"
  }

  @typedoc "An action: see \"Actions\"."
  @type action :: %{
          required(:id) => String.t(),
          optional(:label) => String.t(),
          optional(:instruction) => String.t(),
          optional(:ask) => boolean(),
          optional(:check) => boolean(),
          optional(:menu) => boolean()
        }

  @doc "The plugin's name in Leaf: `\"leaf_ai\"`."
  @spec name() :: String.t()
  def name, do: @plugin

  @doc """
  A starting set of actions (English labels): fix, improve, shorter,
  formal, and "ask" (the writer's own instruction).
  """
  @spec default_actions() :: [action()]
  def default_actions, do: @default_actions

  @doc """
  The editor's `plugins` value for LeafAI with `actions`. Merge it into
  yours when the editor runs other plugins too.

  Options:

    * `:shortcut` — the key that, with Ctrl / Cmd, runs the first action
      (default `"j"`; `nil` for none).
    * `:strings` — the words the plugin draws, translated (keys: `menu`,
      `working`, `cancel`, `revert`, `keep`, `no_answer`, `conflict`,
      `nothing`, `ask_placeholder`, `send`).
    * `:timeout` — milliseconds the browser waits for an answer (default
      120 000).
  """
  @spec plugins([action()], keyword()) :: %{String.t() => map()}
  def plugins(actions, opts \\ []) when is_list(actions) do
    strings =
      Map.merge(
        @default_strings,
        Map.new(Keyword.get(opts, :strings, %{}), fn {k, v} -> {to_string(k), to_string(v)} end)
      )

    %{
      @plugin => %{
        "actions" =>
          for action <- normalize_actions(actions) do
            %{
              "id" => action.id,
              "label" => action.label,
              "ask" => action.ask,
              "check" => action.check,
              "menu" => action.menu
            }
          end,
        "shortcut" => Keyword.get(opts, :shortcut, "j"),
        "strings" => strings,
        "timeout" => Keyword.get(opts, :timeout, 120_000)
      }
    }
  end

  @doc """
  A `toolbar_extra` button that opens the menu of actions. Options:
  `:label` (default "AI"), `:title`, `:icon` (raw markup; trusted only),
  `:glyph`, `:class`, `:collapse` (default `false`: pinned to the row).
  """
  @spec menu_button(keyword()) :: map()
  def menu_button(opts \\ []) do
    toolbar_item("leaf_ai_menu", %{"menu" => true}, Keyword.put_new(opts, :label, "AI"))
  end

  @doc """
  A `toolbar_extra` button that runs one action. Takes the same options as
  `menu_button/1`; `:label` defaults to the action's id.
  """
  @spec button(String.t(), keyword()) :: map()
  def button(action, opts \\ []) when is_binary(action) do
    toolbar_item(
      "leaf_ai:" <> action,
      %{"action" => action},
      Keyword.put_new(opts, :label, action)
    )
  end

  defp toolbar_item(id, data, opts) do
    %{
      id: id,
      plugin: @plugin,
      data: data,
      label: Keyword.get(opts, :label),
      title: Keyword.get(opts, :title, Keyword.get(opts, :label)),
      icon: Keyword.get(opts, :icon),
      glyph: Keyword.get(opts, :glyph, "sparkles"),
      class: Keyword.get(opts, :class),
      collapse: Keyword.get(opts, :collapse, false)
    }
  end

  @doc """
  Runs `action` in the editor `editor_id` from the server (a button of
  your own, a command palette): on the paragraph the writer was last in.
  `instruction` is for an `ask` action. Call it from the LiveView process.
  """
  @spec run(String.t(), String.t(), String.t() | nil) :: :ok
  def run(editor_id, action, instruction \\ nil) when is_binary(action) do
    payload = %{"action" => action}

    payload =
      if is_binary(instruction), do: Map.put(payload, "instruction", instruction), else: payload

    Leaf.push_plugin(editor_id, @plugin, "run", payload)
  end

  @doc """
  Handles a `{:leaf_plugin, message}` from an editor running LeafAI: a
  request is answered in a process of its own (the answer goes straight to
  the editor), a cancel stops it. Call it from the LiveView process.

  Options:

    * `:actions` — required, the same list given to `plugins/2`: only these
      run, each with its own instruction.
    * `:connector` — required: `{module, opts}`, a module, or a function
      of two arguments (see "Connectors").
    * `:allow` — `false` refuses the request (default `true`).
    * `:system` — the system prompt, instead of `LeafAI.Prompt.system/0`.
    * `:check_system` — the proofreading prompt of a check, instead of
      `LeafAI.Prompt.check_system/0`.
    * `:timeout` — milliseconds before giving up (default 110 000).
    * `:messages` — the words sent back on a failure, translated (keys
      `:failed`, `:empty`, `:timeout`, `:not_allowed`, `:unknown_action`,
      `:no_instruction`).

  Returns `:ok`, or `:ignored` for a message that is not LeafAI's.
  """
  @spec handle(map(), keyword()) :: :ok | :ignored
  def handle(message, opts)

  def handle(
        %{plugin: @plugin, event: "request", editor_id: editor_id, payload: payload},
        opts
      )
      when is_map(payload) do
    messages = messages(opts)

    case build_request(editor_id, payload, opts) do
      {:ok, request} ->
        Runner.start(request, Keyword.put(opts, :messages, messages))

      {:error, reason, id} ->
        fail(editor_id, id, Map.fetch!(messages, reason))

      :invalid ->
        :ok
    end
  end

  def handle(
        %{plugin: @plugin, event: "check", editor_id: editor_id, payload: payload},
        opts
      )
      when is_map(payload) do
    messages = messages(opts)

    case build_check(editor_id, payload, opts) do
      {:ok, request} -> Runner.start(request, Keyword.put(opts, :messages, messages))
      {:error, reason, id} -> fail(editor_id, id, Map.fetch!(messages, reason))
      :invalid -> :ok
    end
  end

  def handle(%{plugin: @plugin, event: "cancel", editor_id: editor_id, payload: payload}, _opts)
      when is_map(payload) do
    case payload do
      %{"id" => id} when is_binary(id) -> Runner.cancel(editor_id, id)
      _ -> :ok
    end
  end

  def handle(%{plugin: @plugin}, _opts), do: :ok
  def handle(_message, _opts), do: :ignored

  @doc """
  Unlocks a waiting passage unchanged, with `message` under it (from the
  LiveView process).
  """
  @spec fail(String.t(), String.t(), String.t()) :: :ok
  def fail(editor_id, id, message) do
    Leaf.push_plugin(editor_id, @plugin, "fail", %{"id" => id, "message" => message})
  end

  @doc """
  Puts `markdown` in place of a waiting passage (from the LiveView
  process); for an answer worked out without `handle/2`.
  """
  @spec answer(String.t(), String.t(), String.t()) :: :ok
  def answer(editor_id, id, markdown) when is_binary(markdown) do
    Leaf.push_plugin(editor_id, @plugin, "answer", %{"id" => id, "markdown" => markdown})
  end

  # The request, checked: a known action, and its instruction from the
  # server's list (an `ask` action: the writer's, trimmed and capped).
  defp build_request(
         editor_id,
         %{"id" => id, "action" => action, "markdown" => markdown} = payload,
         opts
       )
       when is_binary(id) and is_binary(action) and is_binary(markdown) do
    actions = opts |> Keyword.fetch!(:actions) |> normalize_actions()
    found = Enum.find(actions, &(&1.id == action))

    cond do
      Keyword.get(opts, :allow, true) != true -> {:error, :not_allowed, id}
      found == nil -> {:error, :unknown_action, id}
      true -> with_instruction(found, payload, editor_id, id, markdown)
    end
  end

  defp build_request(_editor_id, _payload, _opts), do: :invalid

  @max_check_blocks 400
  @max_block_text 5_000
  @max_check_text 40_000

  # A check: a known `check` action and the blocks to read, each
  # `%{"block" => index, "text" => text}`, within the limits.
  defp build_check(editor_id, %{"id" => id, "action" => action, "blocks" => blocks}, opts)
       when is_binary(id) and is_binary(action) and is_list(blocks) do
    actions = opts |> Keyword.fetch!(:actions) |> normalize_actions()
    found = Enum.find(actions, &(&1.id == action and &1.check))
    blocks = check_blocks(blocks)

    cond do
      Keyword.get(opts, :allow, true) != true -> {:error, :not_allowed, id}
      found == nil -> {:error, :unknown_action, id}
      blocks == :too_long -> {:error, :too_long, id}
      true -> {:ok, check_request(editor_id, id, found, blocks)}
    end
  end

  defp build_check(_editor_id, _payload, _opts), do: :invalid

  defp check_blocks(blocks) when length(blocks) > @max_check_blocks, do: :too_long

  defp check_blocks(blocks) do
    blocks =
      for %{"block" => index, "text" => text} <- blocks,
          is_integer(index) and index >= 0 and is_binary(text),
          String.trim(text) != "",
          uniq: true,
          do: %{block: index, text: String.slice(text, 0, @max_block_text)}

    total = blocks |> Enum.map(&String.length(&1.text)) |> Enum.sum()
    if total > @max_check_text, do: :too_long, else: Enum.uniq_by(blocks, & &1.block)
  end

  defp check_request(editor_id, id, action, blocks) do
    %Request{
      kind: :check,
      editor_id: editor_id,
      id: id,
      action: action.id,
      instruction: action.instruction || "",
      markdown: "",
      blocks: blocks
    }
  end

  defp with_instruction(action, payload, editor_id, id, markdown) do
    instruction =
      if action.ask do
        case payload["instruction"] do
          text when is_binary(text) -> text |> String.trim() |> String.slice(0, @max_instruction)
          _ -> ""
        end
      else
        action.instruction
      end

    if instruction in [nil, ""] do
      {:error, :no_instruction, id}
    else
      {:ok,
       %Request{
         editor_id: editor_id,
         id: id,
         action: action.id,
         instruction: instruction,
         markdown: markdown,
         before: string(payload["before"]),
         after: string(payload["after"])
       }}
    end
  end

  defp string(value) when is_binary(value), do: value
  defp string(_), do: ""

  @doc false
  # The actions as the plugin uses them: one per id, string keys or atom.
  def normalize_actions(actions) do
    actions
    |> Enum.map(fn action ->
      get = fn key -> Map.get(action, key, Map.get(action, Atom.to_string(key))) end

      %{
        id: get.(:id),
        label: get.(:label) || get.(:id),
        instruction: get.(:instruction),
        ask: get.(:ask) == true,
        check: get.(:check) == true,
        menu: get.(:menu) != false
      }
    end)
    |> Enum.filter(&(is_binary(&1.id) and &1.id != ""))
    |> Enum.uniq_by(& &1.id)
  end

  defp messages(opts) do
    Map.merge(
      %{
        failed: "The writing helper failed.",
        empty: "The answer was empty.",
        timeout: "No answer came back.",
        not_allowed: "You can't use the writing helper here.",
        too_long: "The text is too long to check at once.",
        unknown_action: "This action is not available.",
        no_instruction: "Write what the AI should do."
      },
      Map.new(Keyword.get(opts, :messages, []))
    )
  end
end
