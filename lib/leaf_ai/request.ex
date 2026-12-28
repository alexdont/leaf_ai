defmodule LeafAI.Request do
  @moduledoc """
  One request from an editor: the passage (`markdown`) with the text
  before and after it, the action, and the instruction the model is given
  (the action's own, or the writer's for an `ask` action).
  """

  @enforce_keys [:editor_id, :id, :action, :instruction, :markdown]
  defstruct [:editor_id, :id, :action, :instruction, :markdown, before: "", after: ""]

  @type t :: %__MODULE__{
          editor_id: String.t(),
          id: String.t(),
          action: String.t(),
          instruction: String.t(),
          markdown: String.t(),
          before: String.t(),
          after: String.t()
        }
end
