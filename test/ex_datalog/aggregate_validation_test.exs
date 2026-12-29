defmodule ExDatalog.AggregateValidationTest do
  use ExUnit.Case, async: true
  alias ExDatalog.{Atom, Constraint, Knowledge, Program, Rule, Term, Value}

  test "integer avg produces a canonical Decimal" do
    program =
      Program.new()
      |> Program.add_relation("score", [:atom, :integer])
      |> Program.add_relation("avg_score", [:atom, :decimal])
      |> Program.add_fact("score", [:a, 2])
      |> Program.add_fact("score", [:a, 4])
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("avg_score", [Term.var("D"), Term.var("M")]),
          [{:positive, Atom.new("score", [Term.var("D"), Term.var("S")])}],
          [Constraint.avg(Term.var("S"), Term.var("M"))]
        )
        | group_by: ["D"]
      })

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert {:a, Value.canonical(Decimal.new("3"))} in Knowledge.get(knowledge, "avg_score")
  end

  test "duplicate aggregate outputs are rejected" do
    duplicate_outputs =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("stats", [:atom, :integer])
      |> Program.add_rule(
        Rule.new(
          Atom.new("stats", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [
            Constraint.count(Term.var("E"), Term.var("N")),
            Constraint.count(Term.var("D"), Term.var("N"))
          ]
        )
      )

    assert {:error, errors} = ExDatalog.validate(duplicate_outputs)
    assert Enum.any?(errors, &(&1.kind == :aggregate_output_bound))
  end

  test "group_by must name a head variable" do
    bad_group =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("stats", [:atom, :integer])
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("stats", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
        | group_by: ["E"]
      })

    assert {:error, group_errors} = ExDatalog.validate(bad_group)
    assert Enum.any?(group_errors, &(&1.kind == :invalid_group_by))
  end
end
