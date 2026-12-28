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
end
