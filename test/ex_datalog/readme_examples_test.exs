defmodule ExDatalog.ReadmeExamplesTest do
  use ExUnit.Case, async: true

  test "README aggregate example materializes the documented counts" do
    defmodule DeptStats do
      use ExDatalog.Schema

      relation :emp do
        field(:name, :atom)
        field(:dept, :atom)
      end

      relation :dept_count do
        field(:dept, :atom)
        field(:n, :integer)
      end

      fact(emp(:alice, :eng))
      fact(emp(:bob, :eng))
      fact(emp(:carol, :sales))

      rule dept_count(D, N) do
        emp(E, D)
        count(E, N)
      end
    end

    {:ok, knowledge} = DeptStats.materialize()

    assert ExDatalog.Knowledge.get(knowledge, "dept_count") ==
             MapSet.new([{:eng, 2}, {:sales, 1}])
  end

  test "README Decimal example canonicalizes 10.00" do
    alias ExDatalog.{Knowledge, Program}

    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("price", [:decimal])
      |> Program.add_fact("price", [Decimal.new("10.00")])
      |> ExDatalog.materialize()

    assert Knowledge.get(knowledge, "price") == MapSet.new([{Decimal.new("10")}])
  end

  test "README parameterized query returns the documented child" do
    alias ExDatalog.{Atom, Program, Query, Term}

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

    assert ExDatalog.query(program, query, %{"who" => :alice}) == {:ok, MapSet.new([{:bob}])}
  end
end
