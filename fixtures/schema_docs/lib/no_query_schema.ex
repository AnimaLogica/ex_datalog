defmodule NoQuerySchema do
  @moduledoc """
  Downstream schema with no queries, used to catch generated query/3 warnings.
  """

  use ExDatalog.Schema

  relation :parent do
    field(:parent, :atom)
    field(:child, :atom)
  end

  fact(parent(:alice, :bob))
end
