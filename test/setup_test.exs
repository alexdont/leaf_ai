defmodule LeafAI.SetupTest do
  # Reads and writes the :leaf_ai application env.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias LeafAI.Connector.PhoenixKitAI
  alias LeafAI.Request

  @actions [
    %{id: "fix", label: "Fix", instruction: "Fix it."},
    %{
      id: "german",
      label: "Translate to German",
      instruction: "German.",
      menu: false,
      button: [label: "DE"]
    },
    %{id: "plain", label: "Plain words", instruction: "Plain.", menu: false},
    %{id: "check", label: "Check", check: true}
  ]

  setup do
    on_exit(fn ->
      Application.delete_env(:leaf_ai, :actions)
      Application.delete_env(:leaf_ai, :connector)
    end)
  end

  defp request(payload \\ %{}) do
    %{
      plugin: "leaf_ai",
      event: "request",
      editor_id: "ed",
      payload: Map.merge(%{"id" => "bm-1", "action" => "fix", "markdown" => "Teh cat."}, payload)
    }
  end

  defp check do
    %{
      plugin: "leaf_ai",
      event: "check",
      editor_id: "ed",
      payload: %{
        "id" => "ck-1",
        "action" => "check",
        "blocks" => [%{"block" => 0, "text" => "Teh cat."}]
      }
    }
  end

  defp echo(answer) do
    test = self()

    fn %Request{} = req, _messages ->
      send(test, {:asked, req})
      answer
    end
  end

  defp pushed do
    assert_receive {:phoenix, :send_update, {{Leaf, "ed"}, assigns}}, 2000
    assigns = Map.new(assigns)
    {assigns.event, assigns.payload}
  end

  defp ids(plugins), do: Enum.map(plugins["leaf_ai"]["actions"], & &1["id"])

  describe "configuration" do
    test "without config, the default actions" do
      assert ids(LeafAI.plugins()) == Enum.map(LeafAI.default_actions(), & &1.id)
    end

    test "the configured actions reach the editor and are the ones handle/2 runs" do
      Application.put_env(:leaf_ai, :actions, @actions)
      Application.put_env(:leaf_ai, :connector, echo({:ok, "The cat."}))

      assert ids(LeafAI.plugins()) == ["fix", "german", "plain", "check"]
      assert LeafAI.plugins(shortcut: nil)["leaf_ai"]["shortcut"] == nil
      assert ids(LeafAI.plugins(shortcut: nil)) == ["fix", "german", "plain", "check"]

      LeafAI.handle(request(%{"action" => "german"}), allow: true)
      assert_receive {:asked, %Request{action: "german", instruction: "German."}}, 2000
      assert {"answer", %{"markdown" => "The cat."}} = pushed()

      LeafAI.handle(request(%{"action" => "improve"}), allow: true)
      assert {"fail", %{"message" => "This action is not available."}} = pushed()
    end

    test "options given to handle/2 win over the configured ones" do
      Application.put_env(:leaf_ai, :connector, fn _, _ ->
        flunk("the configured connector ran")
      end)

      LeafAI.handle(request(), allow: true, actions: @actions, connector: echo({:ok, "x"}))
      assert_receive {:asked, _}, 2000
    end

    test "no connector anywhere fails the request and says why in the log" do
      log =
        capture_log(fn ->
          LeafAI.handle(request(), allow: true)
          assert {"fail", %{"id" => "bm-1", "message" => "The writing helper failed."}} = pushed()
        end)

      assert log =~ "no connector"
    end
  end

  describe "allow" do
    test "left out, a request and a check are refused, with a warning" do
      log =
        capture_log(fn ->
          LeafAI.handle(request(), connector: echo({:ok, "x"}))
          assert {"fail", %{"message" => "You can't use the writing helper here."}} = pushed()
          LeafAI.handle(check(), connector: echo({:ok, "{}"}))
          assert {"fail", %{"id" => "ck-1"}} = pushed()
        end)

      assert log =~ "without :allow"
      refute_received {:asked, _}
    end

    test "only true lets it through" do
      for value <- [false, nil, "true", 1] do
        LeafAI.handle(request(), allow: value, connector: echo({:ok, "x"}))
        assert {"fail", _} = pushed()
      end

      refute_received {:asked, _}
    end
  end

  describe "the person asking" do
    test "scope: puts the user on the request; user_uuid: sets it directly" do
      scope = %{user: %{uuid: "0190-user"}}
      LeafAI.handle(request(), allow: true, scope: scope, connector: echo({:ok, "x"}))
      assert_receive {:asked, %Request{user_uuid: "0190-user"}}, 2000

      LeafAI.handle(check(), allow: true, scope: scope, connector: echo({:ok, "{}"}))
      assert_receive {:asked, %Request{kind: :check, user_uuid: "0190-user"}}, 2000

      LeafAI.handle(request(),
        allow: true,
        user_uuid: "other",
        scope: scope,
        connector: echo({:ok, "x"})
      )

      assert_receive {:asked, %Request{user_uuid: "other"}}, 2000

      LeafAI.handle(request(), allow: true, scope: nil, connector: echo({:ok, "x"}))
      assert_receive {:asked, %Request{user_uuid: nil}}, 2000
    end

    defmodule FakeAI do
      @moduledoc false
      def get_endpoint_by_name(_name), do: %{uuid: "0190-endpoint"}

      def complete(endpoint, _messages, opts) do
        send(self(), {:pk_ai_call, endpoint, opts})
        {:ok, :response}
      end

      def extract_content(:response), do: {:ok, "answer"}
    end

    test "the phoenix_kit_ai connector passes the request's person on" do
      req = %Request{
        editor_id: "ed",
        id: "x",
        action: "fix",
        instruction: "i",
        markdown: "m",
        user_uuid: "0190-user"
      }

      opts = [endpoint: "Writing helper", phoenix_kit_ai: FakeAI]

      assert {:ok, "answer"} = PhoenixKitAI.complete(req, [], opts)
      assert_received {:pk_ai_call, "0190-endpoint", call}
      assert call[:user_uuid] == "0190-user"
      assert call[:source] == "LeafAI"

      PhoenixKitAI.complete(req, [], [user_uuid: "set-here"] ++ opts)
      assert_received {:pk_ai_call, _, call}
      assert call[:user_uuid] == "set-here"

      PhoenixKitAI.complete(%{req | user_uuid: nil}, [], opts)
      assert_received {:pk_ai_call, _, call}
      refute Keyword.has_key?(call, :user_uuid)
    end
  end

  describe "editor_attrs/2" do
    test "allowed: the plugin, the menu button and a button per off-menu action" do
      attrs = LeafAI.editor_attrs(true, actions: @actions)

      assert ids(attrs.plugins) == ["fix", "german", "plain", "check"]

      assert Enum.map(attrs.toolbar_extra, &{&1.id, &1.label}) == [
               {"leaf_ai_menu", "AI"},
               {"leaf_ai:german", "DE"},
               {"leaf_ai:plain", "Plain words"}
             ]
    end

    test "not allowed: nothing of LeafAI, the page's own kept" do
      own = [%{id: "mine", label: "Mine"}]
      other = %{"other_plugin" => %{}}

      for allowed <- [false, nil, "yes"] do
        assert LeafAI.editor_attrs(allowed, actions: @actions, toolbar_extra: own, plugins: other) ==
                 %{plugins: other, toolbar_extra: own}
      end
    end

    test "the page's plugins and buttons are merged in, its buttons first" do
      attrs =
        LeafAI.editor_attrs(true,
          actions: @actions,
          plugins: %{"other_plugin" => %{"x" => 1}},
          toolbar_extra: [%{id: "mine", label: "Mine"}],
          menu_button: [label: "Write"],
          shortcut: "k"
        )

      assert Map.keys(attrs.plugins) |> Enum.sort() == ["leaf_ai", "other_plugin"]
      assert attrs.plugins["leaf_ai"]["shortcut"] == "k"
      assert [%{id: "mine"}, %{id: "leaf_ai_menu", label: "Write"} | _] = attrs.toolbar_extra
    end

    test "menu_button: false draws no menu button; the configured actions are the default" do
      Application.put_env(:leaf_ai, :actions, @actions)
      attrs = LeafAI.editor_attrs(true, menu_button: false)
      assert Enum.map(attrs.toolbar_extra, & &1.id) == ["leaf_ai:german", "leaf_ai:plain"]
    end
  end
end
