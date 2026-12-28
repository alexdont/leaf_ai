defmodule LeafAI.Connector do
  @moduledoc """
  Turns a request into the model's answer.

  `complete/3` gets the request, the chat messages built for it
  (`LeafAI.Prompt.messages/2`) and the connector's options, and returns
  `{:ok, text}` (cleaned with `LeafAI.Prompt.clean/1` before it is
  applied) or `{:error, message}`: a message for the writer, shown under
  the passage. Any other error shows a general one. Never put a key or the
  writer's text in a log line.
  """

  alias LeafAI.Request

  @callback complete(Request.t(), messages :: [map()], opts :: keyword()) ::
              {:ok, String.t()} | {:error, term()}

  @doc false
  # Calls whatever `connector:` was given. A host's function may return
  # anything; the caller sorts it out.
  @spec call(term(), Request.t(), [map()]) :: term()
  def call({module, opts}, request, messages) when is_atom(module) and is_list(opts) do
    module.complete(request, messages, opts)
  end

  def call(module, request, messages) when is_atom(module) and not is_nil(module) do
    module.complete(request, messages, [])
  end

  def call(fun, request, messages) when is_function(fun, 2), do: fun.(request, messages)

  def call(_other, _request, _messages), do: {:error, :no_connector}

  @doc false
  # A key given as `{:env, "NAME"}` is read when it is used, never stored.
  @spec secret(term()) :: String.t() | nil
  def secret({:env, name}) when is_binary(name), do: System.get_env(name)
  def secret(value) when is_binary(value) and value != "", do: value
  def secret(fun) when is_function(fun, 0), do: fun.()
  def secret(_), do: nil
end
