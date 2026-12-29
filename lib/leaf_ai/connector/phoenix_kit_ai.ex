defmodule LeafAI.Connector.PhoenixKitAI do
  @moduledoc """
  An endpoint set up in [phoenix_kit_ai](https://hex.pm/packages/phoenix_kit_ai):
  the model and its key come from the admin's settings, and every call
  goes through its budget, limits and usage log.

      connector: {LeafAI.Connector.PhoenixKitAI, endpoint: "Writing helper"}

  Options:

    * `:endpoint` — required: the endpoint's uuid, its name, or the
      endpoint itself.
    * `:source` — the name the usage log shows (default `"LeafAI"`).
    * `:user_uuid` — whose call it is, for per-person limits and the log.
      Usually left out: `LeafAI.handle(message, scope: scope)` puts the
      person on each request, and this connector passes it on.
    * `:complete_options` — more options for `PhoenixKitAI.complete/3`.

  LeafAI does not depend on phoenix_kit_ai: this connector works when the
  host has it, and says so when it does not.

  phoenix_kit_ai's usage log stores each request and answer in full: the
  writer's text (for a grammar check, most of the document) is kept in
  your database with the call.
  """

  @behaviour LeafAI.Connector

  # phoenix_kit_ai is the host's dependency, not LeafAI's.
  @compile {:no_warn_undefined, [PhoenixKitAI, PhoenixKitAI.Errors]}
  @phoenix_kit_ai PhoenixKitAI

  @impl true
  def complete(request, messages, opts) do
    # `:phoenix_kit_ai` (undocumented): a stand-in module, for tests.
    ai = Keyword.get(opts, :phoenix_kit_ai, @phoenix_kit_ai)

    if Code.ensure_loaded?(ai) do
      with {:ok, endpoint} <- resolve(ai, Keyword.get(opts, :endpoint)),
           {:ok, response} <- ai.complete(endpoint, messages, call_options(request, opts)),
           {:ok, text} <- ai.extract_content(response) do
        {:ok, text}
      else
        {:error, reason} -> {:error, describe(reason)}
        _ -> {:error, "The model did not answer."}
      end
    else
      {:error, "phoenix_kit_ai is not installed."}
    end
  end

  defp resolve(_ai, nil), do: {:error, "No AI endpoint is set up for this editor."}
  defp resolve(_ai, %{uuid: uuid}) when is_binary(uuid), do: {:ok, uuid}

  defp resolve(ai, name_or_uuid) when is_binary(name_or_uuid) do
    if uuid?(name_or_uuid) do
      {:ok, name_or_uuid}
    else
      case ai.get_endpoint_by_name(name_or_uuid) do
        %{uuid: uuid} -> {:ok, uuid}
        _ -> {:error, "No AI endpoint called “#{name_or_uuid}” is set up."}
      end
    end
  end

  defp resolve(_ai, _), do: {:error, "No AI endpoint is set up for this editor."}

  defp uuid?(value),
    do: Regex.match?(~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i, value)

  defp call_options(request, opts) do
    user_uuid = opts[:user_uuid] || request_user(request)

    [source: Keyword.get(opts, :source, "LeafAI")]
    |> then(fn o ->
      if user_uuid, do: Keyword.put(o, :user_uuid, user_uuid), else: o
    end)
    |> Keyword.merge(Keyword.get(opts, :complete_options, []))
  end

  defp request_user(%{user_uuid: uuid}) when is_binary(uuid), do: uuid
  defp request_user(_), do: nil

  # phoenix_kit_ai's own words for its errors, translated, when it has them.
  defp describe(reason) when is_binary(reason), do: reason

  defp describe(reason) do
    errors = Module.concat(@phoenix_kit_ai, Errors)

    if Code.ensure_loaded?(errors) and function_exported?(errors, :message, 1) do
      errors.message(reason)
    else
      "The writing helper failed."
    end
  rescue
    _ -> "The writing helper failed."
  end
end
