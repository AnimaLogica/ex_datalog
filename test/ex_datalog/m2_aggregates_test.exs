defmodule ExDatalog.M2AggregatesTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Constraint, Knowledge, Program, Rule, Term, Value}

  defp d(string), do: Value.canonical(Decimal.new(string))

  defp desk_program do
    Program.new()
    |> Program.add_relation("trade", [:atom, :atom, :decimal])
    |> Program.add_relation("summary", [
      :atom,
      :integer,
      :integer,
      :decimal,
      :decimal,
      :decimal,
      :decimal
    ])
    |> Program.add_fact("trade", [:t1, :a, d("10.00")])
    |> Program.add_fact("trade", [:t2, :a, d("10.0")])
    |> Program.add_fact("trade", [:t3, :a, d("25.00")])
    |> Program.add_fact("trade", [:t4, :b, d("-5.00")])
    |> Program.add_fact("trade", [:t1, :a, d("10.00")])
    |> Program.add_rule(
      Rule.new(
        Atom.new("summary", [
          Term.var("Desk"),
          Term.var("Count"),
          Term.var("Distinct"),
          Term.var("Total"),
          Term.var("Average"),
          Term.var("Min"),
          Term.var("Max")
        ]),
        [{:positive, Atom.new("trade", [Term.var("Id"), Term.var("Desk"), Term.var("Amount")])}],
        [
          Constraint.count(Term.var("Id"), Term.var("Count")),
          Constraint.count_distinct(Term.var("Amount"), Term.var("Distinct")),
          Constraint.sum(Term.var("Amount"), Term.var("Total")),
          Constraint.avg(Term.var("Amount"), Term.var("Average")),
          Constraint.min(Term.var("Amount"), Term.var("Min")),
          Constraint.max(Term.var("Amount"), Term.var("Max"))
        ]
      )
    )
  end

  test "desk fixture matches the independent reducer" do
    {:ok, knowledge} = ExDatalog.materialize(desk_program())
    rows = Knowledge.get(knowledge, "summary")

    trades =
      [
        {:t1, :a, d("10.00")},
        {:t2, :a, d("10.0")},
        {:t3, :a, d("25.00")},
        {:t4, :b, d("-5.00")},
        {:t1, :a, d("10.00")}
      ]
      |> Enum.uniq()

    expected =
      trades
      |> Enum.group_by(&elem(&1, 1))
      |> Enum.map(fn {desk, group} ->
        amounts = Enum.map(group, &elem(&1, 2))
        distinct = amounts |> Enum.map(&Value.canonical/1) |> MapSet.new() |> MapSet.size()
        total = Enum.reduce(amounts, Decimal.new(0), &Decimal.add/2)
        average = Decimal.div(total, Decimal.new(length(amounts)))
        min = Enum.min_by(amounts, & &1, fn a, b -> Decimal.compare(a, b) != :gt end)
        max = Enum.max_by(amounts, & &1, fn a, b -> Decimal.compare(a, b) != :lt end)

        {desk, length(group), distinct, Value.canonical(total), Value.canonical(average),
         Value.canonical(min), Value.canonical(max)}
      end)
      |> MapSet.new()

    assert rows == expected
  end

  test "B6 rejects a constraint that uses an aggregate output" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("big", [:atom])
      |> Program.add_rule(
        Rule.new(
          Atom.new("big", [Term.var("D")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [
            Constraint.count(Term.var("E"), Term.var("N")),
            Constraint.gt(Term.var("N"), Term.const(1))
          ]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :aggregate_dependency))
  end

  test "B7 rejects an already-bound aggregate output" do
    program =
      Program.new()
      |> Program.add_relation("pair", [:atom, :integer])
      |> Program.add_relation("out", [:atom, :integer])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("X"), Term.var("Z")]),
          [{:positive, Atom.new("pair", [Term.var("X"), Term.var("Z")])}],
          [Constraint.count(Term.var("X"), Term.var("Z"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :aggregate_output_bound))
  end

  test "B8 rejects recursion through an aggregate at validation time" do
    program =
      Program.new()
      |> Program.add_relation("a", [:atom, :integer])
      |> Program.add_relation("b", [:atom])
      |> Program.add_rule(
        Rule.new(
          Atom.new("a", [Term.var("X"), Term.var("N")]),
          [{:positive, Atom.new("b", [Term.var("X")])}],
          [Constraint.count(Term.var("X"), Term.var("N"))]
        )
      )
      |> Program.add_rule(
        Rule.new(
          Atom.new("b", [Term.var("X")]),
          [{:positive, Atom.new("a", [Term.var("X"), Term.var("N")])}]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :unstratified_aggregate))
  end

  test "anonymous columns still count both rows with explain on and off" do
    program =
      Program.new()
      |> Program.add_relation("trade", [:any, :atom, :integer])
      |> Program.add_relation("total", [:atom, :integer])
      |> Program.add_fact("trade", [:t1, :a, 10])
      |> Program.add_fact("trade", [:t2, :a, 10])
      |> Program.add_rule(
        Rule.new(
          Atom.new("total", [Term.var("D"), Term.var("S")]),
          [{:positive, Atom.new("trade", [:wildcard, Term.var("D"), Term.var("A")])}],
          [Constraint.sum(Term.var("A"), Term.var("S"))]
        )
      )

    {:ok, plain} = ExDatalog.materialize(program, explain: false)
    {:ok, explained} = ExDatalog.materialize(program, explain: true)
    assert {:a, 20} in Knowledge.get(plain, "total")
    assert Knowledge.get(plain, "total") == Knowledge.get(explained, "total")
  end
end
