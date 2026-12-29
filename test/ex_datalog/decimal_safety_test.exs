defmodule ExDatalog.DecimalSafetyTest do
  use ExUnit.Case, async: false

  alias ExDatalog.{Atom, Callback, Constraint, Knowledge, Program, Rule, Term, Value}

  defmodule DivPreds do
    def third(_x), do: Decimal.div(Decimal.new("1"), Decimal.new("3"))
  end

  defp d(string), do: Value.canonical(Decimal.new(string))

  defp div_program do
    Program.new()
    |> Program.add_relation("pair", [:decimal, :decimal])
    |> Program.add_relation("quot", [:decimal])
    |> Program.add_fact("pair", [Decimal.new("1"), Decimal.new("3")])
    |> Program.add_rule(
      Rule.new(
        Atom.new("quot", [Term.var("Z")]),
        [{:positive, Atom.new("pair", [Term.var("X"), Term.var("Y")])}],
        [Constraint.div(Term.var("X"), Term.var("Y"), Term.var("Z"))]
      )
    )
  end

  defp avg_program do
    Program.new()
    |> Program.add_relation("n", [:integer])
    |> Program.add_relation("mean", [:decimal])
    |> Program.add_fact("n", [1])
    |> Program.add_fact("n", [2])
    |> Program.add_rule(
      Rule.new(
        Atom.new("mean", [Term.var("M")]),
        [{:positive, Atom.new("n", [Term.var("X")])}],
        [Constraint.avg(Term.var("X"), Term.var("M"))]
      )
    )
  end

  test "decimal_precision 5 changes Decimal division" do
    {:ok, default} = ExDatalog.materialize(div_program())
    {:ok, short} = ExDatalog.materialize(div_program(), decimal_precision: 5)

    [{default_q}] = MapSet.to_list(Knowledge.get(default, "quot"))
    [{short_q}] = MapSet.to_list(Knowledge.get(short, "quot"))

    refute default_q == short_q
    assert Decimal.equal?(short_q, Decimal.new("0.33333"))
  end

  test "decimal_precision 5 changes avg" do
    {:ok, default} = ExDatalog.materialize(avg_program())
    {:ok, short} = ExDatalog.materialize(avg_program(), decimal_precision: 5)
    assert Knowledge.get(default, "mean") == Knowledge.get(short, "mean")

    program =
      Program.new()
      |> Program.add_relation("n", [:integer])
      |> Program.add_relation("mean", [:decimal])
      |> Program.add_fact("n", [1])
      |> Program.add_fact("n", [2])
      |> Program.add_fact("n", [4])
      |> Program.add_rule(
        Rule.new(
          Atom.new("mean", [Term.var("M")]),
          [{:positive, Atom.new("n", [Term.var("X")])}],
          [Constraint.avg(Term.var("X"), Term.var("M"))]
        )
      )

    {:ok, wide} = ExDatalog.materialize(program)
    {:ok, narrow} = ExDatalog.materialize(program, decimal_precision: 5)
    [{wide_m}] = MapSet.to_list(Knowledge.get(wide, "mean"))
    [{narrow_m}] = MapSet.to_list(Knowledge.get(narrow, "mean"))
    refute wide_m == narrow_m
  end

  test "each rounding mode can change Decimal division" do
    results =
      for rounding <- [:down, :up, :ceiling, :floor, :half_up, :half_even, :half_down] do
        {:ok, knowledge} =
          ExDatalog.materialize(div_program(), decimal_precision: 5, decimal_rounding: rounding)

        [{quot}] = MapSet.to_list(Knowledge.get(knowledge, "quot"))
        {rounding, quot}
      end

    downs = Enum.find(results, fn {mode, _} -> mode == :down end) |> elem(1)
    ups = Enum.find(results, fn {mode, _} -> mode == :up end) |> elem(1)
    refute downs == ups
  end

  test "a callback Decimal division ignores a hostile caller context" do
    previous = Decimal.Context.get()
    Decimal.Context.set(%Decimal.Context{precision: 1, rounding: :down})

    try do
      program =
        Program.new()
        |> Program.add_relation("src", [:atom])
        |> Program.add_relation("out", [:decimal])
        |> Program.add_fact("src", [:a])
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("Y")]),
            [
              {:positive, Atom.new("src", [Term.var("X")])},
              {:callback, Callback.new(DivPreds, :third, [Term.var("X")], Term.var("Y"))}
            ]
          )
        )

      {:ok, default_k} = ExDatalog.materialize(program)
      {:ok, short_k} = ExDatalog.materialize(program, decimal_precision: 5)
      [{default_result}] = MapSet.to_list(Knowledge.get(default_k, "out"))
      [{short_result}] = MapSet.to_list(Knowledge.get(short_k, "out"))

      refute Decimal.equal?(default_result, Decimal.new("0.3"))
      refute default_result == short_result
      assert Decimal.equal?(short_result, Decimal.new("0.33333"))
    after
      Decimal.Context.set(previous)
    end
  end

  test "Decimal sum with more than 28 significant digits is exact and order-independent" do
    huge = Decimal.new("1" <> String.duplicate("0", 28))
    one = Decimal.new("1")
    two = Decimal.new("2")

    sum_of = fn values ->
      program =
        Enum.reduce(values, Program.new() |> Program.add_relation("n", [:decimal]), fn v, acc ->
          Program.add_fact(acc, "n", [v])
        end)
        |> Program.add_relation("total", [:decimal])
        |> Program.add_rule(
          Rule.new(
            Atom.new("total", [Term.var("T")]),
            [{:positive, Atom.new("n", [Term.var("X")])}],
            [Constraint.sum(Term.var("X"), Term.var("T"))]
          )
        )

      {:ok, knowledge} = ExDatalog.materialize(program)
      [{total}] = MapSet.to_list(Knowledge.get(knowledge, "total"))
      total
    end

    expected = d("10000000000000000000000000003")
    left = sum_of.([huge, one, two])
    right = sum_of.([two, huge, one])
    assert left == expected
    assert right == expected
    assert left == right
  end
end
