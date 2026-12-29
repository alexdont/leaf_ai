defmodule LeafAI.CheckTest do
  use ExUnit.Case, async: true

  alias LeafAI.{Prompt, Request}

  @actions [
    %{id: "check", label: "Check", check: true},
    %{id: "british", label: "Check (UK)", check: true, instruction: "Use British spelling."},
    %{id: "fix", label: "Fix", instruction: "Fix it."}
  ]

  defp check(blocks, extra \\ %{}) do
    %{
      plugin: "leaf_ai",
      event: "check",
      editor_id: "ed",
      payload: Map.merge(%{"id" => "chk-1", "action" => "check", "blocks" => blocks}, extra)
    }
  end

  defp pushed do
    assert_receive {:phoenix, :send_update, {{Leaf, "ed"}, assigns}}, 2000
    assigns = Map.new(assigns)
    {assigns.event, assigns.payload}
  end

  defp answering(json) do
    test = self()

    fn %Request{} = req, messages ->
      send(test, {:asked, req, messages})
      {:ok, json}
    end
  end

  @blocks [%{"block" => 0, "text" => "Teh cat wasnt here."}, %{"block" => 2, "text" => "Fine."}]

  test "a check is answered with the issues that hold up" do
    json = """
    ```json
    {"issues": [
      {"block": 0, "quote": "Teh", "replacement": "The", "reason": " Misspelt. ", "kind": "spelling"},
      {"block": "0", "quote": "wasnt", "replacement": "wasn't", "reason": "Apostrophe.", "kind": "odd"},
      {"block": 0, "quote": "not in the text", "replacement": "x", "kind": "grammar"},
      {"block": 1, "quote": "Fine", "replacement": "Good", "kind": "style"},
      {"block": 2, "quote": "Fine", "replacement": "Fine", "kind": "style"},
      {"block": 2, "quote": "Fine", "replacement": 3, "kind": "style"},
      {"quote": "Teh", "replacement": "The"},
      "junk"
    ]}
    ```
    """

    assert :ok =
             LeafAI.handle(check(@blocks),
               allow: true,
               actions: @actions,
               connector: answering(json)
             )

    assert_receive {:asked, %Request{kind: :check, blocks: blocks}, [system, user]}
    assert blocks == [%{block: 0, text: "Teh cat wasnt here."}, %{block: 2, text: "Fine."}]
    assert system.content =~ "proofreader"
    refute system.content =~ "Also:"
    assert user.content =~ "Block 2:\n<<<\nFine.\n>>>"

    assert pushed() ==
             {"issues",
              %{
                "id" => "chk-1",
                "issues" => [
                  %{
                    "block" => 0,
                    "quote" => "Teh",
                    "replacement" => "The",
                    "reason" => "Misspelt.",
                    "kind" => "spelling"
                  },
                  %{
                    "block" => 0,
                    "quote" => "wasnt",
                    "replacement" => "wasn't",
                    "reason" => "Apostrophe.",
                    "kind" => "grammar"
                  }
                ]
              }}
  end

  test "a check action's instruction is added to the prompt" do
    LeafAI.handle(check(@blocks, %{"action" => "british"}),
      allow: true,
      actions: @actions,
      connector: answering(~s({"issues": []}))
    )

    assert_receive {:asked, %Request{instruction: "Use British spelling."}, [system, _]}
    assert system.content =~ "Also: Use British spelling."
    assert pushed() == {"issues", %{"id" => "chk-1", "issues" => []}}
  end

  test "only a check action checks; a person not allowed is refused" do
    LeafAI.handle(check(@blocks, %{"action" => "fix"}),
      allow: true,
      actions: @actions,
      connector: answering("{}")
    )

    assert pushed() == {"fail", %{"id" => "chk-1", "message" => "This action is not available."}}

    LeafAI.handle(check(@blocks), actions: @actions, connector: answering("{}"), allow: false)
    assert {"fail", %{"message" => "You can't use the writing helper here."}} = pushed()
    refute_received {:asked, _, _}
  end

  test "bad blocks are left out; too much text is refused without asking" do
    blocks = [
      %{"block" => -1, "text" => "x"},
      %{"block" => 1, "text" => "   "},
      %{"block" => "2", "text" => "y"},
      %{"block" => 3, "text" => "Kept."},
      "junk"
    ]

    LeafAI.handle(check(blocks),
      allow: true,
      actions: @actions,
      connector: answering(~s({"issues": []}))
    )

    assert_receive {:asked, %Request{blocks: [%{block: 3, text: "Kept."}]}, _}
    pushed()

    long = for n <- 0..9, do: %{"block" => n, "text" => String.duplicate("a", 4_500)}
    LeafAI.handle(check(long), allow: true, actions: @actions, connector: answering("{}"))

    assert pushed() ==
             {"fail", %{"id" => "chk-1", "message" => "The text is too long to check at once."}}

    many = for n <- 0..400, do: %{"block" => n, "text" => "a"}
    LeafAI.handle(check(many), allow: true, actions: @actions, connector: answering("{}"))
    assert {"fail", %{"message" => "The text is too long to check at once."}} = pushed()
    refute_received {:asked, _, _}
  end

  test "a long text is asked in parts and the issues put together" do
    blocks = for n <- 0..3, do: %{"block" => n, "text" => "Teh " <> String.duplicate("b", 900)}
    test = self()

    connector = fn req, _messages ->
      send(test, {:part, Enum.map(req.blocks, & &1.block)})
      issues = Enum.map(req.blocks, &%{block: &1.block, quote: "Teh", replacement: "The"})
      {:ok, JSON.encode!(%{issues: issues})}
    end

    LeafAI.handle(check(blocks), allow: true, actions: @actions, connector: connector)
    {"issues", %{"issues" => issues}} = pushed()
    assert Enum.map(issues, & &1["block"]) == [0, 1, 2, 3]
    assert_received {:part, [0, 1]}
    assert_received {:part, [2, 3]}
  end

  test "an answer that is no JSON, or a failed part, fails the whole check" do
    LeafAI.handle(check(@blocks),
      allow: true,
      actions: @actions,
      connector: answering("Sure! Teh should be The.")
    )

    assert pushed() == {"fail", %{"id" => "chk-1", "message" => "The writing helper failed."}}

    LeafAI.handle(check(@blocks),
      allow: true,
      actions: @actions,
      connector: fn _, _ -> {:error, "Rate limited"} end
    )

    assert pushed() == {"fail", %{"id" => "chk-1", "message" => "Rate limited"}}
  end

  test "parse_issues reads a bare list, odd brackets and a non-text reason" do
    blocks = [%{block: 0, text: "Teh cat."}]

    assert {:ok, [%{"quote" => "Teh", "reason" => "", "kind" => "grammar"}]} =
             Prompt.parse_issues(
               ~s([{"block":0,"quote":"Teh","replacement":"The","reason":{}}]),
               blocks
             )

    assert {:error, :unreadable} = Prompt.parse_issues("} nothing {", blocks)
    assert {:ok, []} = Prompt.parse_issues(~s({"issues": "none"}), blocks)
  end

  test "the default actions include a check" do
    %{"leaf_ai" => config} = LeafAI.plugins(LeafAI.default_actions())

    assert %{"id" => "check", "check" => true} =
             Enum.find(config["actions"], &(&1["id"] == "check"))
  end

  test "an answer cut off by the token limit keeps the issues that came through whole" do
    blocks = [%{block: 0, text: "Teh cat wasnt {here}."}]

    cut =
      ~s({"issues": [{"block": 0, "quote": "Teh", "replacement": "The", "reason": "a \\"quoted\\" } brace"}, ) <>
        ~s({"block": 0, "quote": "{here}", "replacement": "here", "reason": "x"}, ) <>
        ~s({"block": 0, "quote": "wasnt", "replacement": "wasn't", "reason": "Wrong word: a comp)

    assert {:ok, issues} = Prompt.parse_issues(cut, blocks)
    assert Enum.map(issues, & &1["quote"]) == ["Teh", "{here}"]
    assert hd(issues)["reason"] == ~s(a "quoted" } brace)
    assert {:error, :unreadable} = Prompt.parse_issues(~s({"issues": [{"block": 0, "quo), blocks)
  end
end
