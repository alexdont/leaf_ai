defmodule LeafAI.Request do
  @moduledoc """
  One request from an editor: the passage (`markdown`) with the text
  before and after it, the action, and the instruction the model is given
  (the action's own, or the writer's for an `ask` action).

  A check (`kind: :check`) carries `blocks` instead, `[%{block, text}]`,
  the paragraphs to proofread; `markdown` is empty and `instruction` is
  the action's addition to the proofreading prompt (or empty).

  `user_uuid` is the person asking, when the page said (`handle/2`'s
  `:scope` or `:user_uuid`), for a connector that counts calls per person.
  """

  @enforce_keys [:editor_id, :id, :action, :instruction, :markdown]
  defstruct [
    :editor_id,
    :id,
    :action,
    :instruction,
    :markdown,
    before: "",
    after: "",
    kind: :edit,
    blocks: [],
    user_uuid: nil
  ]

  @type t :: %__MODULE__{
          editor_id: String.t(),
          id: String.t(),
          action: String.t(),
          instruction: String.t(),
          markdown: String.t(),
          before: String.t(),
          after: String.t(),
          kind: :edit | :check,
          blocks: [%{block: non_neg_integer(), text: String.t()}],
          user_uuid: String.t() | nil
        }
end
