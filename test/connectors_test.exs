defmodule LeafAI.ConnectorsTest do
  use ExUnit.Case, async: true

  alias LeafAI.Connector.OpenAI
  alias LeafAI.Connector.PhoenixKitAI
  alias LeafAI.Request

  @req %Request{editor_id: "e", id: "i", action: "fix", instruction: "Fix.", markdown: "Teh cat."}
  @messages [%{role: "user", content: "hi"}]

  defp openai(plug, opts \\ []) do
    OpenAI.complete(
      @req,
      @messages,
      Keyword.merge([model: "m-1", api_key: "sk-test", req_options: [plug: plug]], opts)
    )
  end

  test "posts the messages to chat/completions with the key, and returns the text" do
    test = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test,
        {:request, conn.request_path, Plug.Conn.get_req_header(conn, "authorization"),
         JSON.decode!(body)}
      )

      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "The cat."}}]})
    end

    assert {:ok, "The cat."} =
             openai(plug, base_url: "https://example.test/v1/", temperature: 0.2)

    assert_received {:request, "/v1/chat/completions", ["Bearer sk-test"], body}

    assert body == %{
             "model" => "m-1",
             "messages" => [%{"role" => "user", "content" => "hi"}],
             "temperature" => 0.2
           }
  end

  test "a key from the environment is read when used; none sends no header" do
    test = self()

    plug = fn conn ->
      send(test, {:auth, Plug.Conn.get_req_header(conn, "authorization")})
      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => "ok"}}]})
    end

    System.put_env("LEAF_AI_TEST_KEY", "sk-env")
    assert {:ok, "ok"} = openai(plug, api_key: {:env, "LEAF_AI_TEST_KEY"})
    assert_received {:auth, ["Bearer sk-env"]}
    assert {:ok, "ok"} = openai(plug, api_key: nil)
    assert_received {:auth, []}
  end

  test "HTTP errors become words for the writer, never the response body" do
    for {status, words} <- [
          {401, "refused the key"},
          {429, "busy"},
          {402, "no credit"},
          {503, "having trouble"},
          {400, "refused the request"}
        ] do
      plug = fn conn ->
        conn |> Plug.Conn.put_status(status) |> Req.Test.json(%{"error" => "secret detail"})
      end

      assert {:error, message} = openai(plug)
      assert message =~ words
      refute message =~ "secret"
    end
  end

  test "an answer without text, and no model" do
    plug = fn conn -> Req.Test.json(conn, %{"choices" => []}) end
    assert {:error, "The model did not answer."} = openai(plug)
    assert {:error, "No AI model is set up."} = OpenAI.complete(@req, @messages, model: nil)
  end

  test "a transport error logs the exception's module, not the key" do
    plug = fn conn -> Req.Test.transport_error(conn, :econnrefused) end

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, "The AI service could not be reached."} = openai(plug)
      end)

    assert log =~ "could not be reached"
    refute log =~ "sk-test"
  end

  test "the phoenix_kit_ai connector says so when phoenix_kit_ai is not there" do
    assert {:error, "phoenix_kit_ai is not installed."} =
             PhoenixKitAI.complete(@req, @messages, endpoint: "Writing helper")
  end
end
