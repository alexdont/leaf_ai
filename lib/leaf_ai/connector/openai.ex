defmodule LeafAI.Connector.OpenAI do
  @moduledoc """
  Any OpenAI-compatible chat completions API: OpenAI, OpenRouter, Groq,
  Mistral, Anthropic's OpenAI-compatible endpoint, a local model (Ollama,
  LM Studio, vLLM). No phoenix_kit needed.

      connector: {LeafAI.Connector.OpenAI,
        base_url: "https://openrouter.ai/api/v1",
        api_key: {:env, "OPENROUTER_API_KEY"},
        model: "anthropic/claude-sonnet-5.5"}

  Options:

    * `:model` — required.
    * `:api_key` — the key: a string, `{:env, "NAME"}` (read on each call)
      or a function returning it. Optional for a local model.
    * `:base_url` — default `"https://api.openai.com/v1"`.
    * `:temperature`, `:max_tokens` — sent when given.
    * `:headers` — extra request headers.
    * `:receive_timeout` — milliseconds (default 100 000).
    * `:req_options` — passed to `Req.new/1` (tests use `plug:`).
  """

  @behaviour LeafAI.Connector

  require Logger

  @impl true
  def complete(_request, messages, opts) do
    model = Keyword.get(opts, :model)

    if not is_binary(model) or model == "" do
      {:error, "No AI model is set up."}
    else
      post(messages, model, opts)
    end
  end

  defp post(messages, model, opts) do
    body =
      %{model: model, messages: messages}
      |> maybe_put(:temperature, opts[:temperature])
      |> maybe_put(:max_tokens, opts[:max_tokens])

    headers =
      case LeafAI.Connector.secret(opts[:api_key]) do
        nil -> []
        key -> [{"authorization", "Bearer " <> key}]
      end

    req =
      Req.new(
        [
          url:
            String.trim_trailing(opts[:base_url] || "https://api.openai.com/v1", "/") <>
              "/chat/completions",
          json: body,
          headers: headers ++ Keyword.get(opts, :headers, []),
          receive_timeout: Keyword.get(opts, :receive_timeout, 100_000),
          retry: false
        ] ++ Keyword.get(opts, :req_options, [])
      )

    case Req.post(req) do
      {:ok, %Req.Response{status: 200, body: body}} -> content(body)
      {:ok, %Req.Response{status: status}} -> {:error, status_message(status)}
      {:error, exception} -> transport_error(exception)
    end
  end

  defp content(%{"choices" => [%{"message" => %{"content" => text}} | _]}) when is_binary(text),
    do: {:ok, text}

  defp content(_), do: {:error, "The model did not answer."}

  defp status_message(status) when status in [401, 403], do: "The AI service refused the key."
  defp status_message(402), do: "The AI service account has no credit left."
  defp status_message(404), do: "The AI model was not found."
  defp status_message(429), do: "The AI service is busy. Try again in a moment."
  defp status_message(status) when status >= 500, do: "The AI service is having trouble."
  defp status_message(_), do: "The AI service refused the request."

  defp transport_error(exception) do
    # The module only: a message can carry the URL, never the key, but
    # nothing request-derived goes into the log.
    Logger.warning(
      "[LeafAI] the AI service could not be reached (#{inspect(exception.__struct__)})"
    )

    {:error, "The AI service could not be reached."}
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
