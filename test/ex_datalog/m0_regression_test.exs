defmodule ExDatalog.M0RegressionTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ExDatalog.{Atom, Knowledge, Program, Rule, Term}

  @storages [ExDatalog.Storage.Map, ExDatalog.Storage.ETS]

  defp path_hop_program do
    Program.new()
    |> Program.add_relation("edge", [:atom, :atom])
    |> Program.add_relation("path", [:atom, :atom])
    |> Program.add_relation("hop", [:atom, :atom])
    |> Program.add_fact("edge", [:a, :b])
    |> Program.add_fact("edge", [:b, :c])
    |> Program.add_fact("edge", [:c, :d])
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])},
          {:positive, Atom.new("hop", [Term.var("Y"), Term.var("Z")])}
        ]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("hop", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("path", [Term.var("X"), Term.var("Y")])}]
      )
    )
  end

  defp left_recursive_path do
    Program.new()
    |> Program.add_relation("edge", [:atom, :atom])
    |> Program.add_relation("path", [:atom, :atom])
    |> Program.add_fact("edge", [:a, :b])
    |> Program.add_fact("edge", [:b, :c])
    |> Program.add_fact("edge", [:c, :d])
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("path", [Term.var("Y"), Term.var("Z")])},
          {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}
        ]
      )
    )
  end

  describe "B1-B5" do
    test "B1 magic sets on mutually recursive path/hop returns the full goal" do
      {:ok, knowledge} =
        ExDatalog.materialize(path_hop_program(),
          strategy: :magic_sets,
          goal: {"path", [:a, :_]}
        )

      result = Knowledge.match(knowledge, "path", [:a, :_])
      assert result == MapSet.new([{:a, :b}, {:a, :c}, {:a, :d}])
      assert knowledge.stats.termination == :fixpoint
      assert knowledge.stats.strategy_fallback == :mutual_recursion
    end

    test "B2 left-recursive magic sets does not raise and matches ordinary evaluation" do
      program = left_recursive_path()
      {:ok, full} = ExDatalog.materialize(program)

      {:ok, magic} =
        ExDatalog.materialize(program, strategy: :magic_sets, goal: {"path", [:a, :_]})

      assert Knowledge.match(magic, "path", [:a, :_]) == Knowledge.match(full, "path", [:a, :_])
      assert knowledge_paths(magic) == MapSet.new([{:a, :b}, {:a, :c}, {:a, :d}])
    end

    test "B3 an already-bound arithmetic result is an equality check" do
      program =
        Program.new()
        |> Program.add_relation("t", [:integer, :integer, :integer])
        |> Program.add_relation("good", [:integer, :integer, :integer])
        |> Program.add_fact("t", [1, 2, 99])
        |> Program.add_rule(
          Rule.new(
            Atom.new("good", [Term.var("X"), Term.var("Y"), Term.var("Z")]),
            [{:positive, Atom.new("t", [Term.var("X"), Term.var("Y"), Term.var("Z")])}],
            [ExDatalog.Constraint.add(Term.var("X"), Term.var("Y"), Term.var("Z"))]
          )
        )

      {:ok, knowledge} = ExDatalog.materialize(program)
      assert Knowledge.get(knowledge, "good") == MapSet.new()
    end

    test "B4 an exact iteration boundary is complete" do
      program =
        Program.new()
        |> Program.add_relation("edge", [:atom, :atom])
        |> Program.add_relation("path", [:atom, :atom])
        |> Program.add_fact("edge", [:a, :b])
        |> Program.add_rule(
          Rule.new(
            Atom.new("path", [Term.var("X"), Term.var("Y")]),
            [{:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}]
          )
        )

      {:ok, knowledge} = ExDatalog.materialize(program, max_iterations: 1)
      assert knowledge.stats.termination == :fixpoint
      assert {:a, :b} in Knowledge.get(knowledge, "path")
    end

    test "B5 a zero-positive-body rule derives from an empty database" do
      program =
        Program.new()
        |> Program.add_relation("blocked", [:atom])
        |> Program.add_relation("ok", [:atom])
        |> Program.add_rule(
          Rule.new(
            Atom.new("ok", [Term.const(:yes)]),
            [{:negative, Atom.new("blocked", [Term.const(:yes)])}]
          )
        )

      {:ok, knowledge} = ExDatalog.materialize(program)
      assert {:yes} in Knowledge.get(knowledge, "ok")
    end
  end

  describe "fail-closed evaluation" do
    test "an incomplete lower stratum cannot authorize via negation" do
      program =
        Program.new()
        |> Program.add_relation("seed", [:atom])
        |> Program.add_relation("reach", [:atom])
        |> Program.add_relation("allowed", [:atom])
        |> Program.add_fact("seed", [:a])
        |> Program.add_rule(
          Rule.new(
            Atom.new("reach", [Term.var("X")]),
            [{:positive, Atom.new("seed", [Term.var("X")])}]
          )
        )
        |> Program.add_rule(
          Rule.new(
            Atom.new("reach", [Term.const(:b)]),
            [{:positive, Atom.new("reach", [Term.const(:a)])}]
          )
        )
        |> Program.add_rule(
          Rule.new(
            Atom.new("allowed", [Term.const(:b)]),
            [{:negative, Atom.new("reach", [Term.const(:b)])}]
          )
        )

      assert {:error, %ExDatalog.EvaluationError{reason: :iteration_limit}} =
               ExDatalog.materialize(program, max_iterations: 1)
    end

    test "partial results carry scope and completeness" do
      program =
        Program.new()
        |> Program.add_relation("parent", [:atom, :atom])
        |> Program.add_relation("ancestor", [:atom, :atom])
        |> Program.add_fact("parent", [:a, :b])
        |> Program.add_fact("parent", [:b, :c])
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

      assert {:partial, knowledge, _reason} =
               ExDatalog.materialize(program,
                 max_iterations: 1,
                 on_incomplete: :partial,
                 goal: {"ancestor", [:a, :_]}
               )

      assert knowledge.stats.completeness == :partial
      assert knowledge.stats.scope == {:goal, "ancestor"}
    end

    test "unknown options are rejected" do
      program = Program.new() |> Program.add_relation("edge", [:atom, :atom])

      assert {:error, %ExDatalog.EvaluationError{reason: :invalid_option}} =
               ExDatalog.materialize(program, iteration_limit: 100)
    end

    test "goal-restricted complete results record scope" do
      {:ok, knowledge} =
        path_hop_program()
        |> ExDatalog.materialize(goal: {"path", [:a, :_]})

      assert knowledge.stats.scope == {:goal, "path"}
      assert Knowledge.get(knowledge, "path") == MapSet.new([{:a, :b}, {:a, :c}, {:a, :d}])
    end
  end

  describe "both backends" do
    test "ETS tables are released after evaluation" do
      owned = fn ->
        Enum.filter(:ets.all(), fn table -> :ets.info(table, :owner) == self() end)
      end

      before = owned.()

      for storage <- @storages do
        {:ok, _} = ExDatalog.materialize(path_hop_program(), storage: storage)
      end

      assert owned.() == before
    end
  end

  property "magic sets match ordinary evaluation on the goal relation" do
    check all(
            edges <-
              list_of(tuple({member_of([:a, :b, :c]), member_of([:a, :b, :c])}), max_length: 6),
            shape <- member_of([:left, :right, :reordered, :mutual]),
            max_runs: 40
          ) do
      program =
        Enum.reduce(edges, path_program(shape), fn {from, to}, acc ->
          Program.add_fact(acc, "edge", [from, to])
        end)

      {:ok, full} = ExDatalog.materialize(program)

      {:ok, magic} =
        ExDatalog.materialize(program, strategy: :magic_sets, goal: {"path", [:a, :_]})

      assert Knowledge.match(magic, "path", [:a, :_]) == Knowledge.match(full, "path", [:a, :_])

      if shape in [:right, :reordered] do
        assert magic.stats.strategy_effective == :magic_sets
      end
    end
  end

  defp path_program(:left), do: left_recursive_path_base()
  defp path_program(:right), do: right_recursive_path_base()
  defp path_program(:reordered), do: reordered_path_base()
  defp path_program(:mutual), do: mutually_recursive_path_base()

  defp path_base do
    Program.new()
    |> Program.add_relation("edge", [:atom, :atom])
    |> Program.add_relation("path", [:atom, :atom])
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}]
      )
    )
  end

  defp left_recursive_path_base do
    path_base()
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("path", [Term.var("Y"), Term.var("Z")])},
          {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}
        ]
      )
    )
  end

  defp right_recursive_path_base do
    path_base()
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])},
          {:positive, Atom.new("path", [Term.var("Y"), Term.var("Z")])}
        ]
      )
    )
  end

  defp reordered_path_base do
    right_recursive_path_base()
    |> then(fn program -> %{program | rules: Enum.reverse(program.rules)} end)
  end

  defp mutually_recursive_path_base do
    path_base()
    |> Program.add_relation("reach", [:atom, :atom])
    |> Program.add_rule(
      Rule.new(
        Atom.new("reach", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("path", [Term.var("X"), Term.var("Y")])}]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("path", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])},
          {:positive, Atom.new("reach", [Term.var("Y"), Term.var("Z")])}
        ]
      )
    )
  end

  defp knowledge_paths(knowledge), do: Knowledge.match(knowledge, "path", [:a, :_])
end
