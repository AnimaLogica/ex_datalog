defmodule ExDatalog.ReleaseBlockersTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Constraint, EvaluationError, Explain, Program, Rule, Term}
  alias ExDatalog.Engine.Naive

  Code.require_file("../../examples/positions_pnl.ex", __DIR__)

  test "option values are rejected as invalid_option" do
    program = Program.new() |> Program.add_relation("p", [:atom]) |> Program.add_fact("p", [:a])

    cases = [
      [timeout_ms: :infinity],
      [timeout_ms: 0],
      [callback_timeout_ms: -5],
      [max_iterations: nil],
      [strategy: :unknown],
      [decimal_precision: 0],
      [decimal_rounding: :sideways],
      [goal: "path"],
      [goal: {"missing", [:a]}],
      [goal: {"p", [:a, :b]}]
    ]

    for opts <- cases do
      assert {:error, %EvaluationError{reason: :invalid_option}} =
               ExDatalog.materialize(program, opts)
    end
  end

  test "direct engine evaluation validates the goal" do
    program = Program.new() |> Program.add_relation("p", [:atom]) |> Program.add_fact("p", [:a])
    {:ok, ir} = ExDatalog.compile(program)

    assert {:error, %EvaluationError{reason: :invalid_option}} =
             Naive.evaluate(ir, goal: {"missing", [:a]})
  end

  test "aggregate provenance records the evidence marker" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("dept_count", [:atom, :integer])
      |> Program.add_fact("emp", [:a, :eng])
      |> Program.add_fact("emp", [:b, :eng])
      |> Program.add_rule(
        Rule.new(
          Atom.new("dept_count", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program, explain: true)
    [derivation] = knowledge.provenance.fact_origins["dept_count"][{:eng, 2}]
    assert derivation.body == []
    assert derivation.id == {0, []}
    assert derivation.aggregate.ops == [:count]
    assert derivation.aggregate.group == %{"D" => :eng}
    assert derivation.aggregate.input_count == 2
    assert derivation.aggregate.witnesses == :not_retained

    {:ok, tree} = Explain.explain(knowledge, "dept_count", {:eng, 2})
    assert tree.aggregate.input_count == 2
  end

  defmodule QueryPreds do
    def even?(n), do: rem(n, 2) == 0
    def double(n, factor), do: n * factor
  end

  defmodule QueryCallbackSchema do
    use ExDatalog.Schema

    predicate(:even?, ExDatalog.ReleaseBlockersTest.QueryPreds, :even?, [:integer], :boolean)

    predicate(
      :double,
      ExDatalog.ReleaseBlockersTest.QueryPreds,
      :double,
      [:integer, :integer],
      :value
    )

    relation :n do
      field(:v, :integer)
    end

    fact(n(2))
    fact(n(3))

    query :evens do
      find(V)

      where do
        n(V)
        even?(V)
      end
    end

    query :doubled, [:factor] do
      find(V, D)

      where do
        n(V)
        double(V, param(:factor), D)
      end
    end
  end

  test "DSL queries resolve boolean and value callbacks" do
    {:ok, knowledge} = QueryCallbackSchema.materialize()
    assert {:ok, rows} = QueryCallbackSchema.query(:evens, knowledge, %{})
    assert rows == MapSet.new([{2}])

    assert {:ok, doubled} = QueryCallbackSchema.query(:doubled, knowledge, %{factor: 3})
    assert MapSet.member?(doubled, {2, 6})
    assert MapSet.member?(doubled, {3, 9})
  end

  test "finance validation rejects inconsistent trades without raising" do
    {trades, marks, allocations} =
      {PositionsPnL.golden_trades(), PositionsPnL.golden_marks(),
       PositionsPnL.golden_allocations()}

    dup_alloc = [
      {:t3, :t1, Decimal.new("50")},
      {:t3, :t1, Decimal.new("50")},
      {:t3, :t2, Decimal.new("20")}
    ]

    assert {:error, :duplicate_allocation} = PositionsPnL.validate(trades, marks, dup_alloc)

    non_fifo = [{:t3, :t2, Decimal.new("50")}, {:t3, :t1, Decimal.new("70")}]
    assert {:error, :allocation_mismatch} = PositionsPnL.validate(trades, marks, non_fifo)

    early_sell = [
      {:t1, :alpha, :xyz, :buy, Decimal.new("10"), Decimal.new("10.00"), 2},
      {:t2, :alpha, :xyz, :sell, Decimal.new("10"), Decimal.new("11.00"), 1}
    ]

    assert {:error, reason} =
             PositionsPnL.validate(early_sell, [{:xyz, Decimal.new("12")}], [
               {:t2, :t1, Decimal.new("10")}
             ])

    assert reason in [:allocation_order, :allocation_mismatch, :oversell]

    short = [{:t1, :alpha, :xyz, :short, Decimal.new("10"), Decimal.new("10.00"), 1}]
    assert {:error, :invalid_side} = PositionsPnL.validate(short, marks, [])

    assert {:error, _} = PositionsPnL.validate(:bad, marks, allocations)

    duplicated = trades ++ [hd(trades)]
    assert PositionsPnL.allocate_fifo(duplicated) == PositionsPnL.allocate_fifo(trades)
  end
end
