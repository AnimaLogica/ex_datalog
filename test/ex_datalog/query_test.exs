defmodule ExDatalog.QueryTest do
  use ExUnit.Case, async: false

  alias ExDatalog.{Atom, Constraint, Program, Query, Rule, Term}

  defmodule CountTick do
    def tick(_x) do
      :ets.update_counter(:query_snapshot_count, :n, 1)
      true
    end
  end

  defmodule Family do
    use ExDatalog.Schema

    relation :parent do
      field(:parent, :atom)
      field(:child, :atom)
    end

    relation :ancestor do
      field(:ancestor, :atom)
      field(:descendant, :atom)
    end

    fact(parent(:alice, :bob))
    fact(parent(:bob, :carol))

    rule ancestor(X, Y) do
      parent(X, Y)
    end

    rule ancestor(X, Z) do
      parent(X, Y)
      ancestor(Y, Z)
    end

    query :descendants_of_alice do
      find(Y)
      where(ancestor(:alice, Y))
    end

    query :descendants, [:who] do
      find(Y)

      where do
        ancestor(Who, Y)
        eq(Who, param(:who))
      end
    end

    query :where_first, [:who] do
      where do
        ancestor(Who, Y)
        eq(Who, param(:who))
      end

      find(Y)
    end
  end

  defp ancestor_program do
    Program.new()
    |> Program.add_relation("parent", [:atom, :atom])
    |> Program.add_relation("ancestor", [:atom, :atom])
    |> Program.add_fact("parent", [:alice, :bob])
    |> Program.add_fact("parent", [:bob, :carol])
    |> Program.add_rule(
      Rule.new(
        Atom.new("ancestor", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])}]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("ancestor", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])},
          {:positive, Atom.new("ancestor", [Term.var("Y"), Term.var("Z")])}
        ]
      )
    )
  end

  defp descendants_query do
    Query.new(
      name: :descendants,
      params: [{"who", :atom}],
      find: ["Y"],
      body: [{:positive, Atom.new("ancestor", [{:param, "who"}, Term.var("Y")])}]
    )
  end

  test "parameterized query matches an equivalent derived relation" do
    program =
      ancestor_program()
      |> Program.add_relation("descendants", [:atom])
      |> Program.add_rule(
        Rule.new(
          Atom.new("descendants", [Term.var("Y")]),
          [{:positive, Atom.new("ancestor", [Term.const(:alice), Term.var("Y")])}]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    derived = knowledge |> ExDatalog.Knowledge.get("descendants") |> MapSet.new(fn {y} -> {y} end)
    {:ok, result} = ExDatalog.query(program, descendants_query(), %{"who" => :alice})
    assert result == derived
  end

  test "successive calls with different parameters do not leak" do
    program = ancestor_program()
    {:ok, alice} = ExDatalog.query(program, descendants_query(), %{"who" => :alice})
    {:ok, bob} = ExDatalog.query(program, descendants_query(), %{who: :bob})
    assert alice == MapSet.new([{:bob}, {:carol}])
    assert bob == MapSet.new([{:carol}])
  end

  test "rejects missing, extra, and wrong-type parameters" do
    program = ancestor_program()

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_parameters}} =
             ExDatalog.query(program, descendants_query(), %{})

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_parameters}} =
             ExDatalog.query(program, descendants_query(), %{"who" => :alice, "extra" => 1})

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_parameters}} =
             ExDatalog.query(program, descendants_query(), %{"who" => "alice"})
  end

  test "querying a snapshot does not rerun base rules" do
    table = :ets.new(:query_snapshot_count, [:named_table, :public, :set])
    :ets.insert(table, {:n, 0})

    program =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_relation("ancestor", [:atom, :atom])
      |> Program.add_fact("parent", [:alice, :bob])
      |> Program.add_fact("parent", [:bob, :carol])
      |> Program.add_rule(
        Rule.new(
          Atom.new("ancestor", [Term.var("X"), Term.var("Y")]),
          [
            {:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])},
            {:callback, ExDatalog.Callback.new(__MODULE__.CountTick, :tick, [Term.var("X")])}
          ]
        )
      )
      |> Program.add_rule(
        Rule.new(
          Atom.new("ancestor", [Term.var("X"), Term.var("Z")]),
          [
            {:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])},
            {:positive, Atom.new("ancestor", [Term.var("Y"), Term.var("Z")])}
          ]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    [{:n, after_materialize}] = :ets.lookup(table, :n)
    assert after_materialize > 0

    {:ok, result} = ExDatalog.query(knowledge, descendants_query(), %{"who" => :alice})
    assert result == MapSet.new([{:bob}, {:carol}])
    assert :ets.lookup(table, :n) == [{:n, after_materialize}]
    :ets.delete(table)
  end

  test "rejects an incomplete snapshot" do
    program = ancestor_program()

    assert {:partial, knowledge, _} =
             ExDatalog.materialize(program, max_iterations: 1, on_incomplete: :partial)

    assert {:error,
            %ExDatalog.EvaluationError{reason: :incomplete_snapshot, detail: :incomplete_snapshot}} =
             ExDatalog.query(knowledge, descendants_query(), %{"who" => :alice})
  end

  test "rejects a goal-scoped snapshot when the query needs the truncated relation" do
    {:ok, knowledge} =
      ExDatalog.materialize(ancestor_program(), goal: {"ancestor", [:alice, :_]})

    assert {:error,
            %ExDatalog.EvaluationError{
              reason: :incomplete_snapshot,
              detail: :goal_scoped_snapshot
            }} = ExDatalog.query(knowledge, descendants_query(), %{"who" => :alice})
  end

  test "negation and constraints work in a query body" do
    program =
      Program.new()
      |> Program.add_relation("person", [:atom])
      |> Program.add_relation("blocked", [:atom])
      |> Program.add_fact("person", [:alice])
      |> Program.add_fact("person", [:bob])
      |> Program.add_fact("blocked", [:bob])

    query =
      Query.new(
        find: ["P"],
        body: [
          {:positive, Atom.new("person", [Term.var("P")])},
          {:negative, Atom.new("blocked", [Term.var("P")])}
        ],
        constraints: [Constraint.neq(Term.var("P"), Term.const(:nobody))]
      )

    {:ok, result} = ExDatalog.query(program, query, %{})
    assert result == MapSet.new([{:alice}])
  end

  test "injection strings are treated as data" do
    program =
      Program.new()
      |> Program.add_relation("note", [:string])
      |> Program.add_fact("note", ["alice"])
      |> Program.add_fact("note", ["bob"])

    query =
      Query.new(
        params: [{"text", :string}],
        find: ["T"],
        body: [{:positive, Atom.new("note", [Term.var("T")])}],
        constraints: [
          %Constraint{op: :eq, left: Term.var("T"), right: {:param, "text"}, result: nil}
        ]
      )

    {:ok, result} = ExDatalog.query(program, query, %{"text" => "alice\") ; drop"})
    assert result == MapSet.new()
  end

  test "repeated projected variables keep projection order" do
    query =
      Query.new(
        params: [{"who", :atom}],
        find: ["Y", "Y"],
        body: [{:positive, Atom.new("ancestor", [{:param, "who"}, Term.var("Y")])}]
      )

    {:ok, result} = ExDatalog.query(ancestor_program(), query, %{"who" => :alice})
    assert result == MapSet.new([{:bob, :bob}, {:carol, :carol}])
  end

  test "empty results are an empty set" do
    {:ok, result} = ExDatalog.query(ancestor_program(), descendants_query(), %{"who" => :carol})
    assert result == MapSet.new()
  end

  test "both backends agree" do
    program = ancestor_program()

    {:ok, map_result} =
      ExDatalog.query(program, descendants_query(), %{"who" => :alice},
        storage: ExDatalog.Storage.Map
      )

    {:ok, ets_result} =
      ExDatalog.query(program, descendants_query(), %{"who" => :alice},
        storage: ExDatalog.Storage.ETS
      )

    assert map_result == ets_result
  end

  test "DSL parameterized queries and generated helpers" do
    {:ok, knowledge} = Family.materialize()
    assert Family.query(:descendants_of_alice, knowledge) == [:bob, :carol]

    assert {:ok, result} = Family.query(:descendants, knowledge, %{who: :alice})
    assert result == MapSet.new([{:bob}, {:carol}])

    assert {:ok, reversed} = Family.query(:where_first, Family.program(), %{who: :bob})
    assert reversed == MapSet.new([{:carol}])
  end

  test "legacy query/2 still returns a sorted list" do
    {:ok, knowledge} = Family.materialize()
    assert Family.query(:descendants_of_alice, knowledge) == [:bob, :carol]
  end
end
