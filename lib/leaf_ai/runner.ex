defmodule LeafAI.Runner do
  @moduledoc false
  # A request worked on in a process of its own, watched by another: the
  # answer, a crash, the LiveView leaving, a cancel or the time running out,
  # whichever comes first. The answer goes to the editor from here
  # (`Leaf.push_plugin/5` to the LiveView's pid).

  require Logger

  alias LeafAI.{Connector, Prompt, Request}

  @default_timeout 110_000

  @spec start(Request.t(), keyword()) :: :ok
  def start(%Request{} = request, opts) do
    live_view = self()
    prune()

    {:ok, pid} = Task.start(fn -> supervise(live_view, request, opts) end)
    Process.put({__MODULE__, request.editor_id, request.id}, pid)
    :ok
  end

  @spec cancel(String.t(), String.t()) :: :ok
  def cancel(editor_id, id) do
    case Process.delete({__MODULE__, editor_id, id}) do
      pid when is_pid(pid) -> send(pid, :cancel)
      _ -> nil
    end

    :ok
  end

  defp supervise(live_view, request, opts) do
    view_ref = Process.monitor(live_view)
    parent = self()
    timeout = Keyword.get(opts, :timeout, @default_timeout)
    messages = Keyword.fetch!(opts, :messages)

    {worker, worker_ref} =
      spawn_monitor(fn -> send(parent, {:leaf_ai_result, self(), call(request, opts)}) end)

    receive do
      {:leaf_ai_result, ^worker, result} ->
        Process.demonitor(worker_ref, [:flush])
        deliver(live_view, request, result, messages)

      {:DOWN, ^worker_ref, :process, _, _reason} ->
        deliver(live_view, request, {:error, :crashed}, messages)

      {:DOWN, ^view_ref, :process, _, _reason} ->
        Process.exit(worker, :kill)

      :cancel ->
        Process.exit(worker, :kill)
    after
      timeout ->
        Process.exit(worker, :kill)
        deliver(live_view, request, {:error, :timeout}, messages)
    end
  end

  defp call(%Request{kind: :check} = request, opts) do
    connector = Keyword.fetch!(opts, :connector)

    # A long text in parts, asked side by side; all of them or an error.
    request.blocks
    |> chunks()
    |> Task.async_stream(
      fn blocks ->
        part = %{request | blocks: blocks}
        messages = Prompt.check_messages(part, Keyword.get(opts, :check_system))

        case Connector.call(connector, part, messages) do
          {:ok, text} when is_binary(text) -> Prompt.parse_issues(text, blocks)
          {:error, reason} -> {:error, reason}
          _ -> {:error, :failed}
        end
      end,
      max_concurrency: 3,
      timeout: :infinity,
      ordered: true
    )
    |> Enum.reduce_while({:issues, []}, fn
      {:ok, {:ok, issues}}, {:issues, acc} -> {:cont, {:issues, acc ++ issues}}
      {:ok, {:error, reason}}, _ -> {:halt, {:error, reason}}
      _, _ -> {:halt, {:error, :crashed}}
    end)
  rescue
    e ->
      Logger.error("[LeafAI] the connector raised #{inspect(e.__struct__)}")
      {:error, :crashed}
  end

  defp call(request, opts) do
    messages = Prompt.messages(request, Keyword.get(opts, :system))
    Connector.call(Keyword.fetch!(opts, :connector), request, messages)
  rescue
    e ->
      Logger.error("[LeafAI] the connector raised #{inspect(e.__struct__)}")
      {:error, :crashed}
  catch
    kind, _ ->
      Logger.error("[LeafAI] the connector failed (#{kind})")
      {:error, :crashed}
  end

  # About 2 000 characters to a part, whole blocks: the answer to a text
  # full of mistakes is longer than the text, and must fit the model's
  # answer limit (cut off, only the issues that came through whole count).
  defp chunks(blocks) do
    blocks
    |> Enum.chunk_while(
      {[], 0},
      fn block, {acc, size} ->
        len = String.length(block.text)

        if acc != [] and size + len > 2_000,
          do: {:cont, Enum.reverse(acc), {[block], len}},
          else: {:cont, {[block | acc], size + len}}
      end,
      fn
        {[], _} -> {:cont, {[], 0}}
        {acc, _} -> {:cont, Enum.reverse(acc), {[], 0}}
      end
    )
  end

  defp deliver(live_view, request, {:issues, issues}, _messages) do
    Leaf.push_plugin(live_view, request.editor_id, LeafAI.name(), "issues", %{
      "id" => request.id,
      "issues" => issues
    })
  end

  defp deliver(live_view, request, result, messages) do
    case normalize(result, messages) do
      {:ok, markdown} ->
        Leaf.push_plugin(live_view, request.editor_id, LeafAI.name(), "answer", %{
          "id" => request.id,
          "markdown" => markdown
        })

      {:error, message} ->
        Leaf.push_plugin(live_view, request.editor_id, LeafAI.name(), "fail", %{
          "id" => request.id,
          "message" => message
        })
    end
  end

  @doc false
  # A connector's result: the markdown to apply, or the message to show.
  def normalize(result, messages) do
    case result do
      {:ok, text} when is_binary(text) -> non_empty(Prompt.clean(text), messages)
      {:error, :timeout} -> {:error, messages.timeout}
      {:error, :unreadable} -> {:error, Map.get(messages, :unreadable, messages.failed)}
      {:error, message} when is_binary(message) and message != "" -> {:error, message}
      _ -> {:error, messages.failed}
    end
  end

  defp non_empty("", messages), do: {:error, messages.empty}
  defp non_empty(markdown, _messages), do: {:ok, markdown}

  defp prune do
    for {{__MODULE__, _, _} = key, pid} <- Process.get(), not Process.alive?(pid) do
      Process.delete(key)
    end

    :ok
  end
end
