defmodule LeafAI.Prompt do
  @moduledoc """
  What a model is sent for a request, and how its answer is made ready to
  apply. Connectors use `messages/2`; a connector of your own may build
  its own.
  """

  alias LeafAI.Request

  @system """
  You edit one passage of a Markdown document. Do only the task given. Answer
  with the new passage alone: no explanation, no quotes, no code fence around it.
  Keep its Markdown structure (headings, list items) and its formatting:
  bold, italic, strikethrough, underline (<u>), inline code and links stay
  on the words they cover. Write in the passage's own language. Do what the
  task asks even where it means changing these. The text around the passage
  is given for context only: never repeat or change it.
  """

  @doc "The default system prompt."
  @spec system() :: String.t()
  def system, do: @system

  @doc """
  The chat messages for `request`: the system prompt (`system`, default
  `system/0`) and one user message with the context, the task and the
  passage.
  """
  @spec messages(Request.t(), String.t() | nil) :: [%{role: String.t(), content: String.t()}]
  def messages(%Request{} = request, system \\ nil) do
    [
      %{role: "system", content: system || @system},
      %{role: "user", content: user(request)}
    ]
  end

  defp user(%Request{} = request) do
    """
    Text before the passage (context only):
    <<<
    #{request.before}
    >>>

    Text after the passage (context only):
    <<<
    #{request.after}
    >>>

    Task: #{request.instruction}

    The passage:
    <<<
    #{request.markdown}
    >>>
    """
  end

  @doc """
  A model's answer made ready to apply: trimmed, without a code fence or
  the `<<< >>>` markers around it.
  """
  @spec clean(String.t()) :: String.t()
  def clean(text) when is_binary(text) do
    text
    |> String.trim()
    |> String.replace(~r/\A```[a-zA-Z]*\n(.*)\n```\z/s, "\\1")
    |> String.replace(~r/\A<<<\s*(.*?)\s*>>>\z/s, "\\1")
    |> String.trim()
  end

  @check_system """
  You are a proofreader. You get numbered blocks of one document. Find real
  mistakes: spelling, grammar, punctuation, and words that are plainly wrong
  for their sentence. Do not rewrite for taste or report correct text.

  For each mistake give:
  - "block": the block's number
  - "quote": the wrong words, copied character for character from that block,
    as few as possible (a word or two) but enough to be unique in the block
  - "replacement": the corrected words for the quote ("" to delete them)
  - "reason": one short sentence, in the block's own language
  - "kind": "spelling", "grammar", "punctuation" or "style"

  Answer with JSON only, no code fence: {"issues": [...]}. With no mistakes,
  answer {"issues": []}.
  """

  @kinds ~w(spelling grammar punctuation style)

  @doc "The default system prompt of a check."
  @spec check_system() :: String.t()
  def check_system, do: @check_system

  @doc """
  The chat messages for a check (`kind: :check`): the proofreading prompt
  (`system`, default `check_system/0`, with the action's instruction added)
  and the numbered blocks.
  """
  @spec check_messages(Request.t(), String.t() | nil) :: [
          %{role: String.t(), content: String.t()}
        ]
  def check_messages(%Request{kind: :check} = request, system \\ nil) do
    system =
      case request.instruction do
        "" -> system || @check_system
        nil -> system || @check_system
        extra -> (system || @check_system) <> "\nAlso: " <> extra
      end

    blocks =
      Enum.map_join(request.blocks, "\n\n", fn %{block: n, text: text} ->
        "Block #{n}:\n<<<\n#{text}\n>>>"
      end)

    [%{role: "system", content: system}, %{role: "user", content: blocks}]
  end

  @doc """
  The issues in a model's answer to a check, kept only when they hold up:
  a block that was sent, a quote found in that block's text, a replacement
  that differs from it. Each is `%{"block", "quote", "replacement",
  "reason", "kind"}`. `{:error, :unreadable}` when the answer is no JSON.
  """
  @spec parse_issues(String.t(), [%{block: non_neg_integer(), text: String.t()}]) ::
          {:ok, [map()]} | {:error, :unreadable}
  def parse_issues(text, blocks) when is_binary(text) do
    texts = Map.new(blocks, &{&1.block, &1.text})

    with {:ok, decoded} <- decode(text) do
      list =
        case decoded do
          %{"issues" => list} when is_list(list) -> list
          list when is_list(list) -> list
          _ -> []
        end

      {:ok,
       list
       |> Enum.flat_map(&issue(&1, texts))
       |> Enum.uniq_by(&{&1["block"], &1["quote"]})
       |> Enum.take(300)}
    end
  end

  # The answer as JSON: whole, or the object inside words around it.
  defp decode(text) do
    cleaned = clean(text)

    case JSON.decode(cleaned) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> decode_inner(cleaned)
    end
  end

  defp decode_inner(cleaned) do
    with {from, _} <- :binary.match(cleaned, "{"),
         [_ | _] = ends <- :binary.matches(cleaned, "}"),
         {to, 1} when to > from <- List.last(ends),
         {:ok, decoded} <- JSON.decode(binary_part(cleaned, from, to - from + 1)) do
      {:ok, decoded}
    else
      _ -> {:error, :unreadable}
    end
  end

  defp issue(%{"block" => block, "quote" => quote} = raw, texts) when is_binary(quote) do
    block = to_block(block)
    replacement = raw["replacement"]
    text = Map.get(texts, block)

    if is_binary(text) and quote != "" and String.contains?(text, quote) and
         is_binary(replacement) and replacement != quote do
      [
        %{
          "block" => block,
          "quote" => quote,
          "replacement" => replacement,
          "reason" => reason(raw["reason"]),
          "kind" => if(raw["kind"] in @kinds, do: raw["kind"], else: "grammar")
        }
      ]
    else
      []
    end
  end

  defp issue(_raw, _texts), do: []

  defp reason(text) when is_binary(text), do: text |> String.trim() |> String.slice(0, 300)
  defp reason(_), do: ""

  defp to_block(n) when is_integer(n), do: n

  defp to_block(n) when is_binary(n) do
    case Integer.parse(n) do
      {i, ""} -> i
      _ -> nil
    end
  end

  defp to_block(_), do: nil
end
