defmodule DownstreamSchema do
  @moduledoc """
  Downstream schema used to check that generated query metadata is documented.
  """

  use ExDatalog.Schema

  relation :parent do
    field(:parent, :atom)
    field(:child, :atom)
  end

  fact(parent(:alice, :bob))

  query :children_of_alice do
    find(Y)
    where(parent(:alice, Y))
  end

  query :children, [:who] do
    find(Y)

    where do
      parent(Who, Y)
      eq(Who, param(:who))
    end
  end
end
