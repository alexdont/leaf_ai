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

  1. Load the plugin script in `assets/js/app.js` (a PhoenixKit app
     already loads Leaf's, so only the second line):

         import "../../deps/leaf/priv/static/assets/leaf.js"
         import "../../deps/leaf_ai/priv/static/assets/leaf_ai.js"

  2. Configure the actions and the model once (see "Configuration").

  3. Put it on the editor, for the people who may use it:

         <.leaf_editor id="notes" content={@md} {LeafAI.editor_attrs(@can_use_ai)} />

  4. Answer in the LiveView:

         def handle_info({:leaf_plugin, %{plugin: "leaf_ai"} = message}, socket) do
           LeafAI.handle(message, allow: socket.assigns.can_use_ai)
           {:noreply, socket}
         end

     `allow: true` is required: without it the request is refused.

  ## Configuration

      config :leaf_ai,
        actions: LeafAI.default_actions(),
        connector: {LeafAI.Connector.OpenAI, api_key: {:env, "OPENAI_API_KEY"}, model: "gpt-4o-mini"}

  Both are defaults: `plugins/2`, `editor_attrs/2` and `handle/2` take
  `actions:` (and `handle/2` takes `connector:`) to use others on one page.
  Without config, the actions are `default_actions/0` and there is no
  connector.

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

  require Logger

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
  The editor's `plugins` value for LeafAI with `actions` (default: the
  configured ones, see "Configuration"). Merge it into yours when the
  editor runs other plugins too, or use `editor_attrs/2`, which does.

  Options:

    * `:shortcut` — the key that, with Ctrl / Cmd, runs the first action
      (default `"j"`; `nil` for none).
    * `:strings` — the words the plugin draws, translated (keys: `menu`,
      `working`, `cancel`, `revert`, `keep`, `no_answer`, `conflict`,
      `nothing`, `ask_placeholder`, `send`).
    * `:timeout` — milliseconds the browser waits for an answer (default
      120 000).
  """
  @spec plugins() :: %{String.t() => map()}
  def plugins, do: plugins(configured_actions(), [])

  @doc """
  `plugins/2` with the configured actions (given options), or with
  `actions` and no options.
  """
  @spec plugins([action()] | keyword()) :: %{String.t() => map()}
  def plugins([{key, _} | _] = opts) when is_atom(key), do: plugins(configured_actions(), opts)
  def plugins(actions) when is_list(actions), do: plugins(actions, [])

  @spec plugins([action()], keyword()) :: %{String.t() => map()}
  def plugins(actions, opts) when is_list(actions) do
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
  The editor's `plugins` and `toolbar_extra` in one, for the person in
  front of it: with `allowed?` true, the plugin, the menu button and a
  button for each action kept off the menu (`menu: false`); with anything
  else, none of it. Spread it on the editor:

      <.leaf_editor id="notes" content={@md} {LeafAI.editor_attrs(@can_use_ai)} />

  Options:

    * `:actions` — instead of the configured ones.
    * `:plugins` — the editor's other plugins, merged in.
    * `:toolbar_extra` — the editor's other buttons, put first.
    * `:menu_button` — options for `menu_button/1`, or `false` for no menu
      button.
    * `:shortcut`, `:strings`, `:timeout` — as for `plugins/2`.

  An action's own button takes the options of `button/2` from the
  action's `:button` key (`button: [label: "DE"]`); its label is the
  action's otherwise.

  This only decides what is drawn: `handle/2` still needs `allow:`.
  """
  @spec editor_attrs(boolean(), keyword()) :: %{plugins: map(), toolbar_extra: [map()]}
  def editor_attrs(allowed?, opts \\ []) do
    own_plugins = Keyword.get(opts, :plugins) || %{}
    own_toolbar = Keyword.get(opts, :toolbar_extra) || []

    if allowed? == true do
      actions = Keyword.get(opts, :actions) || configured_actions()

      menu =
        case Keyword.get(opts, :menu_button, []) do
          false -> []
          menu_opts -> [menu_button(menu_opts)]
        end

      buttons =
        for raw <- actions,
            [action] <- [normalize_actions([raw])],
            not action.menu do
          button(action.id, Keyword.put_new(raw_button_opts(raw), :label, action.label))
        end

      %{
        plugins:
          Map.merge(
            own_plugins,
            plugins(actions, Keyword.take(opts, [:shortcut, :strings, :timeout]))
          ),
        toolbar_extra: own_toolbar ++ menu ++ buttons
      }
    else
      %{plugins: own_plugins, toolbar_extra: own_toolbar}
    end
  end

  defp raw_button_opts(raw) when is_map(raw) do
    case Map.get(raw, :button, Map.get(raw, "button")) do
      opts when is_list(opts) -> opts
      _ -> []
    end
  end

  defp raw_button_opts(_), do: []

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

    * `:allow` — `true` lets the request run. Anything else refuses it,
      and so does leaving it out (with a warning in the log), so a page
      can't open paid calls to everyone by forgetting it.
    * `:actions` — the same list given to `plugins/2`: only these run,
      each with its own instruction. Default: the configured ones.
    * `:connector` — `{module, opts}`, a module, or a function of two
      arguments (see "Connectors"). Default: the configured one.
    * `:scope` — the person asking, for a connector that counts calls per
      person: the request's `user_uuid` is the scope's `user.uuid`
      (a PhoenixKit scope). `:user_uuid` sets it directly.
    * `:system` — the system prompt, instead of `LeafAI.Prompt.system/0`.
    * `:check_system` — the proofreading prompt of a check, instead of
      `LeafAI.Prompt.check_system/0`.
    * `:timeout` — milliseconds before giving up (default 110 000).
    * `:messages` — the words sent back on a failure, translated (keys
      `:failed`, `:empty`, `:timeout`, `:not_allowed`, `:unknown_action`,
      `:no_instruction`).

  Returns `:ok`, or `:ignored` for a message that is not LeafAI's.
  """
  @spec handle(map()) :: :ok | :ignored
  def handle(message), do: handle(message, [])

  @spec handle(map(), keyword()) :: :ok | :ignored
  def handle(message, opts)

  def handle(
        %{plugin: @plugin, event: "request", editor_id: editor_id, payload: payload},
        opts
      )
      when is_map(payload) do
    opts = resolve(opts)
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
    opts = resolve(opts)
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
      not allowed?(opts) -> {:error, :not_allowed, id}
      found == nil -> {:error, :unknown_action, id}
      is_nil(opts[:connector]) -> no_connector(id)
      true -> with_instruction(found, payload, editor_id, id, markdown, opts[:user_uuid])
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
      not allowed?(opts) -> {:error, :not_allowed, id}
      found == nil -> {:error, :unknown_action, id}
      blocks == :too_long -> {:error, :too_long, id}
      is_nil(opts[:connector]) -> no_connector(id)
      true -> {:ok, %{check_request(editor_id, id, found, blocks) | user_uuid: opts[:user_uuid]}}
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

  defp with_instruction(action, payload, editor_id, id, markdown, user_uuid) do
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
         after: string(payload["after"]),
         user_uuid: user_uuid
       }}
    end
  end

  # The options with the configured defaults filled in, and the person.
  defp resolve(opts) do
    opts
    |> Keyword.put_new_lazy(:actions, &configured_actions/0)
    |> Keyword.put(
      :connector,
      Keyword.get(opts, :connector) || Application.get_env(:leaf_ai, :connector)
    )
    |> Keyword.put(:user_uuid, Keyword.get(opts, :user_uuid) || scope_user_uuid(opts[:scope]))
  end

  defp configured_actions, do: Application.get_env(:leaf_ai, :actions) || @default_actions

  defp scope_user_uuid(%{user: %{uuid: uuid}}) when is_binary(uuid), do: uuid
  defp scope_user_uuid(_), do: nil

  defp allowed?(opts) do
    case Keyword.fetch(opts, :allow) do
      {:ok, true} ->
        true

      {:ok, _} ->
        false

      :error ->
        Logger.warning(
          "[LeafAI] handle/2 was called without :allow, so the request was refused. " <>
            "Pass allow: true for the people who may use the writing helper."
        )

        false
    end
  end

  defp no_connector(id) do
    Logger.error(
      "[LeafAI] no connector: pass :connector to handle/2 or set config :leaf_ai, connector: …"
    )

    {:error, :failed, id}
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
