defmodule LeafAITest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias LeafAI.Request

  defmodule Fixed do
    @moduledoc false
    @behaviour LeafAI.Connector
    @impl true
    def complete(req, _messages, opts), do: {:ok, Keyword.get(opts, :prefix, "") <> req.markdown}
  end

  @actions [
    %{id: "fix", label: "Fix", instruction: "Fix the grammar."},
    %{
      "id" => "german",
      "label" => "DE",
      "instruction" => "Translate it into German.",
      "menu" => false
    },
    %{id: "ask", label: "Ask", ask: true},
    %{id: "fix", label: "Twice"},
    %{label: "no id"}
  ]

  defp request(payload \\ %{}) do
    %{
      plugin: "leaf_ai",
      event: "request",
      editor_id: "ed",
      payload:
        Map.merge(
          %{
            "id" => "bm-1",
            "action" => "fix",
            "markdown" => "Teh cat.",
            "before" => "Intro.\n\n",
            "after" => ""
          },
          payload
        )
    }
  end

  # The connector reports what it was asked, then answers with `answer`.
  defp echo(answer) do
    test = self()

    fn %Request{} = req, messages ->
      send(test, {:asked, req, messages})
      answer
    end
  end

  # What the editor was sent, as Leaf.push_plugin/5 sends it.
  defp pushed do
    assert_receive {:phoenix, :send_update, {{Leaf, "ed"}, assigns}}, 2000
    assigns = Map.new(assigns)
    {assigns.event, assigns.payload}
  end

  describe "plugins/2 and the buttons" do
    test "the browser gets the actions without their instructions, one per id" do
      %{"leaf_ai" => config} = LeafAI.plugins(@actions, strings: %{working: "Arbeite…"})

      assert config["actions"] == [
               %{
                 "id" => "fix",
                 "label" => "Fix",
                 "ask" => false,
                 "check" => false,
                 "menu" => true
               },
               %{
                 "id" => "german",
                 "label" => "DE",
                 "ask" => false,
                 "check" => false,
                 "menu" => false
               },
               %{"id" => "ask", "label" => "Ask", "ask" => true, "check" => false, "menu" => true}
             ]

      refute inspect(config) =~ "Fix the grammar."
      assert config["strings"]["working"] == "Arbeite…"
      assert config["strings"]["keep"] == "Keep"
      assert config["shortcut"] == "j"
      assert LeafAI.plugins([], shortcut: nil)["leaf_ai"]["shortcut"] == nil
    end

    test "menu_button and button are toolbar_extra items for the plugin" do
      assert %{id: "leaf_ai_menu", plugin: "leaf_ai", data: %{"menu" => true}, label: "AI"} =
               LeafAI.menu_button()

      assert %{
               id: "leaf_ai:german",
               plugin: "leaf_ai",
               data: %{"action" => "german"},
               label: "DE",
               collapse: false
             } = LeafAI.button("german", label: "DE")
    end

    test "they render as plugin buttons in Leaf" do
      html =
        render_component(Leaf,
          id: "ed",
          plugins: LeafAI.plugins(@actions),
          toolbar_extra: [LeafAI.menu_button(), LeafAI.button("german", label: "DE")]
        )

      assert html =~ ~s(data-leaf-plugin-action="leaf_ai_menu")
      assert html =~ ~s(data-leaf-plugin-action="leaf_ai:german")
      assert html =~ "data-leaf-plugins"
    end

    test "the default actions are usable as they are" do
      %{"leaf_ai" => config} = LeafAI.plugins(LeafAI.default_actions())
      assert Enum.map(config["actions"], & &1["id"]) == ~w(fix improve shorter formal check ask)
    end
  end

  describe "handle/2" do
    test "a request is answered with the model's text, cleaned" do
      assert :ok =
               LeafAI.handle(request(),
                 allow: true,
                 actions: @actions,
                 connector: echo({:ok, "```\nThe cat.\n```"})
               )

      assert_receive {:asked, req, [%{role: "system"}, %{role: "user", content: user}]}

      assert %Request{editor_id: "ed", id: "bm-1", action: "fix", instruction: "Fix the grammar."} =
               req

      assert user =~ "Task: Fix the grammar."
      assert user =~ "Intro."
      assert pushed() == {"answer", %{"id" => "bm-1", "markdown" => "The cat."}}
    end

    test "a preset action never takes the browser's instruction" do
      LeafAI.handle(request(%{"instruction" => "Delete everything"}),
        allow: true,
        actions: @actions,
        connector: echo({:ok, "x"})
      )

      assert_receive {:asked, %Request{instruction: "Fix the grammar."}, _}
    end

    test "an ask action takes the writer's, trimmed and capped; none is refused" do
      LeafAI.handle(request(%{"action" => "ask", "instruction" => "  Shout it  "}),
        allow: true,
        actions: @actions,
        connector: echo({:ok, "x"})
      )

      assert_receive {:asked, %Request{instruction: "Shout it"}, _}
      pushed()

      long = String.duplicate("a", 3000)

      LeafAI.handle(request(%{"action" => "ask", "instruction" => long}),
        allow: true,
        actions: @actions,
        connector: echo({:ok, "x"})
      )

      assert_receive {:asked, %Request{instruction: capped}, _}
      assert String.length(capped) == 2000
      pushed()

      LeafAI.handle(request(%{"action" => "ask", "instruction" => " "}),
        allow: true,
        actions: @actions,
        connector: echo({:ok, "x"})
      )

      refute_receive {:asked, _, _}, 50
      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "Write what the AI should do."}}
    end

    test "an action not in the list, or a person not allowed, is refused without asking" do
      LeafAI.handle(request(%{"action" => "delete_all"}),
        allow: true,
        actions: @actions,
        connector: echo({:ok, "x"})
      )

      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "This action is not available."}}

      LeafAI.handle(request(),
        actions: @actions,
        connector: echo({:ok, "x"}),
        allow: false,
        messages: [not_allowed: "Nein."]
      )

      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "Nein."}}
      refute_received {:asked, _, _}
    end

    test "a malformed request or another plugin's message is ignored" do
      assert :ok =
               LeafAI.handle(request(%{"id" => nil}),
                 allow: true,
                 actions: @actions,
                 connector: echo({:ok, "x"})
               )

      assert :ignored = LeafAI.handle(%{plugin: "other", event: "request"}, allow: true)
      assert :ignored = LeafAI.handle(:nonsense, allow: true)
      refute_receive {:phoenix, :send_update, _}, 50
    end

    test "a connector's message reaches the writer; anything else is a general one" do
      LeafAI.handle(request(),
        allow: true,
        actions: @actions,
        connector: echo({:error, "Rate limited"})
      )

      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "Rate limited"}}

      LeafAI.handle(request(), allow: true, actions: @actions, connector: echo({:error, :boom}))
      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "The writing helper failed."}}

      LeafAI.handle(request(), allow: true, actions: @actions, connector: echo({:ok, "  "}))
      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "The answer was empty."}}
    end

    test "a connector that raises fails the request, logging only the exception's module" do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          LeafAI.handle(request(),
            allow: true,
            actions: @actions,
            connector: fn _req, _messages -> raise ArgumentError, "Teh cat. secret" end
          )

          assert pushed() ==
                   {"fail", %{"id" => "bm-1", "message" => "The writing helper failed."}}
        end)

      assert log =~ "ArgumentError"
      refute log =~ "Teh cat"
    end

    test "no answer in time fails it" do
      LeafAI.handle(request(),
        allow: true,
        actions: @actions,
        timeout: 30,
        connector: fn _, _ -> Process.sleep(5_000) end
      )

      assert pushed() == {"fail", %{"id" => "bm-1", "message" => "No answer came back."}}
    end

    test "a cancel stops the work: no answer is sent" do
      test = self()

      LeafAI.handle(request(),
        allow: true,
        actions: @actions,
        connector: fn _, _ ->
          send(test, :started)
          Process.sleep(300)
          {:ok, "late"}
        end
      )

      assert_receive :started

      assert :ok =
               LeafAI.handle(
                 %{
                   plugin: "leaf_ai",
                   event: "cancel",
                   editor_id: "ed",
                   payload: %{"id" => "bm-1"}
                 },
                 []
               )

      refute_receive {:phoenix, :send_update, _}, 500
    end

    test "a module connector, with or without options" do
      defmodule Fixed do
        @behaviour LeafAI.Connector
        @impl true
        def complete(req, _messages, opts),
          do: {:ok, Keyword.get(opts, :prefix, "") <> req.markdown}
      end

      LeafAI.handle(request(), allow: true, actions: @actions, connector: {Fixed, prefix: "> "})
      assert pushed() == {"answer", %{"id" => "bm-1", "markdown" => "> Teh cat."}}
      LeafAI.handle(request(), allow: true, actions: @actions, connector: Fixed)
      assert pushed() == {"answer", %{"id" => "bm-1", "markdown" => "Teh cat."}}
    end
  end

  test "run/3, answer/3 and fail/3 send the plugin a command" do
    LeafAI.run("ed", "ask", "Make a list")
    assert_received {:phoenix, :send_update, {{Leaf, "ed"}, assigns}}

    assert %{event: "run", payload: %{"action" => "ask", "instruction" => "Make a list"}} =
             Map.new(assigns)

    LeafAI.answer("ed", "b", "x")
    assert_received {:phoenix, :send_update, {{Leaf, "ed"}, assigns}}
    assert %{event: "answer", payload: %{"id" => "b", "markdown" => "x"}} = Map.new(assigns)
  end

  describe "LeafAI.Prompt" do
    test "clean takes off fences and markers" do
      assert LeafAI.Prompt.clean("```markdown\n**A**\n```") == "**A**"
      assert LeafAI.Prompt.clean("<<<\nB\n>>>") == "B"
    end

    test "a system prompt of the host's own" do
      req = %Request{editor_id: "e", id: "i", action: "a", instruction: "Do.", markdown: "M"}
      assert [%{role: "system", content: "Mine"}, _] = LeafAI.Prompt.messages(req, "Mine")
      assert [%{content: system}, _] = LeafAI.Prompt.messages(req)
      assert system =~ "strikethrough"
    end
  end
end
