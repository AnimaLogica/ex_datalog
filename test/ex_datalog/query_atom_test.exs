defmodule ExDatalog.QueryAtomTest do
  use ExUnit.Case, async: false

  alias ExDatalog.{Atom, Program, Query, Term}

  test "query calls do not grow the atom table" do
    program =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_fact("parent", [:alice, :bob])

    query =
      Query.new(
        params: [{"who", :atom}],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    {:ok, _} = ExDatalog.query(program, query, %{who: :alice}, storage: ExDatalog.Storage.ETS)
    before = :erlang.system_info(:atom_count)

    Enum.each(1..50, fn _ ->
      {:ok, _} = ExDatalog.query(program, query, %{who: :alice}, storage: ExDatalog.Storage.ETS)
    end)

    assert :erlang.system_info(:atom_count) == before
  end
end
