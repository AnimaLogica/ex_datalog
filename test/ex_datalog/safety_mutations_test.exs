defmodule ExDatalog.SafetyMutationsTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Constraint, Knowledge, Program, Rule, Term}

  test "sum over an any column holding integers and Decimals is rejected" do
    program =
      Program.new()
      |> Program.add_relation("n", [:any])
      |> Program.add_relation("total", [:any])
      |> Program.add_fact("n", [1])
      |> Program.add_fact("n", [Decimal.new("2")])
      |> Program.add_rule(
        Rule.new(
          Atom.new("total", [Term.var("T")]),
          [{:positive, Atom.new("n", [Term.var("X")])}],
          [Constraint.sum(Term.var("X"), Term.var("T"))]
        )
      )

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_aggregate_input}} =
             ExDatalog.materialize(program)
  end

  test "a variable shared by integer and string columns names the rule and types" do
    program =
      Program.new()
      |> Program.add_relation("n", [:integer])
      |> Program.add_relation("s", [:string])
      |> Program.add_relation("out", [:integer])
      |> Program.add_fact("n", [1])
      |> Program.add_fact("s", ["1"])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("X")]),
          [
            {:positive, Atom.new("n", [Term.var("X")])},
            {:positive, Atom.new("s", [Term.var("X")])}
          ]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)

    error =
      Enum.find(errors, fn err ->
        err.kind == :type_mismatch and err.context[:variable] == "X"
      end)

    assert error
    assert error.context.rule_index == 0
    assert :integer in error.context.types
    assert :string in error.context.types
    assert error.message =~ "rule 0"
    assert error.message =~ "X"
  end

  test "a user relation named magic_path_bf falls back and matches ordinary evaluation" do
    program =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_relation("magic_path_bf", [:atom])
      |> Program.add_fact("edge", [:a, :b])
      |> Program.add_fact("edge", [:b, :c])
      |> Program.add_fact("magic_path_bf", [:keep])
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
            {:positive, Atom.new("path", [Term.var("Y"), Term.var("Z")])}
          ]
        )
      )

    {:ok, full} = ExDatalog.materialize(program)

    {:ok, magic} =
      ExDatalog.materialize(program, strategy: :magic_sets, goal: {"path", [:a, :_]})

    assert magic.stats.strategy_effective == :semi_naive
    assert magic.stats.strategy_fallback == :magic_name_collision
    assert Knowledge.match(magic, "path", [:a, :_]) == Knowledge.match(full, "path", [:a, :_])
    assert {:keep} in Knowledge.get(magic, "magic_path_bf")
  end

  test "a short timeout_ms is honoured instead of a 30 second default" do
    program =
      Program.new()
      |> Program.add_relation("p", [:atom])
      |> Program.add_relation("q", [:atom])
      |> Program.add_fact("p", [:a])
      |> Program.add_rule(
        Rule.new(
          Atom.new("q", [Term.var("X")]),
          [
            {:positive, Atom.new("p", [Term.var("X")])},
            {:callback, ExDatalog.Callback.new(__MODULE__.Slow, :wait, [Term.var("X")])}
          ]
        )
      )

    started = System.monotonic_time(:millisecond)

    assert {:error, %ExDatalog.EvaluationError{reason: :timeout}} =
             ExDatalog.materialize(program, timeout_ms: 40, callback_timeout_ms: 1000)

    assert System.monotonic_time(:millisecond) - started < 5_000
  end

  defmodule Slow do
    def wait(_x) do
      Process.sleep(200)
      true
    end
  end
end
