defmodule ExDatalog.DifferentialCoverageTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ExDatalog.{
    AbductionSpike,
    Atom,
    Callback,
    Constraint,
    Knowledge,
    Program,
    Rule,
    Term,
    Value
  }

  @nodes [:a, :b, :c]

  defp edge_gen do
    gen all(from <- member_of(@nodes), to <- member_of(@nodes)) do
      {from, to}
    end
  end

  defp path_program(edges) do
    program =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])

    program =
      Enum.reduce(edges, program, fn {f, t}, acc -> Program.add_fact(acc, "edge", [f, t]) end)

    program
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
  end

  property "Map and ETS agree on generated path programs" do
    check all(edges <- list_of(edge_gen(), max_length: 8), max_runs: 25) do
      program = path_program(edges)
      {:ok, map_k} = ExDatalog.materialize(program, storage: ExDatalog.Storage.Map)
      {:ok, ets_k} = ExDatalog.materialize(program, storage: ExDatalog.Storage.ETS)
      assert Knowledge.get(map_k, "path") == Knowledge.get(ets_k, "path")
      assert Knowledge.get(map_k, "edge") == Knowledge.get(ets_k, "edge")
    end
  end

  property "explain on and off agree on derived facts" do
    check all(edges <- list_of(edge_gen(), max_length: 8), max_runs: 25) do
      program = path_program(edges)
      {:ok, plain} = ExDatalog.materialize(program, explain: false)
      {:ok, explained} = ExDatalog.materialize(program, explain: true)
      assert Knowledge.get(plain, "path") == Knowledge.get(explained, "path")
      assert explained.provenance != nil
      assert plain.provenance == nil
    end
  end

  property "deliberately invalid programs are rejected" do
    check all(
            kind <- member_of([:undefined, :arity, :unsafe, :type]),
            max_runs: 20
          ) do
      program = invalid_program(kind)
      assert {:error, errors} = ExDatalog.validate(program)
      assert errors != []
    end
  end

  defp invalid_program(:undefined) do
    Program.new()
    |> Program.add_relation("p", [:atom])
    |> Program.add_rule(
      Rule.new(Atom.new("q", [Term.var("X")]), [{:positive, Atom.new("p", [Term.var("X")])}])
    )
  end

  defp invalid_program(:arity) do
    program = Program.new() |> Program.add_relation("p", [:atom])
    %{program | facts: [{"p", [:a, :b]}]}
  end

  defp invalid_program(:unsafe) do
    Program.new()
    |> Program.add_relation("p", [:atom])
    |> Program.add_relation("q", [:atom])
    |> Program.add_rule(
      Rule.new(Atom.new("q", [Term.var("X")]), [{:positive, Atom.new("p", [Term.var("Y")])}])
    )
  end

  defp invalid_program(:type) do
    program = Program.new() |> Program.add_relation("p", [:integer])
    %{program | facts: [{"p", [:a]}]}
  end

  test "a count over an incomplete lower stratum does not succeed" do
    program =
      Program.new()
      |> Program.add_relation("src", [:atom])
      |> Program.add_relation("mid", [:atom])
      |> Program.add_relation("n", [:integer])
      |> Program.add_fact("src", [:a])
      |> Program.add_rule(
        Rule.new(
          Atom.new("mid", [Term.var("X")]),
          [
            {:positive, Atom.new("src", [Term.var("X")])},
            {:callback, Callback.new(__MODULE__.Slow, :wait, [Term.var("X")])}
          ]
        )
      )
      |> Program.add_rule(
        Rule.new(
          Atom.new("n", [Term.var("C")]),
          [{:positive, Atom.new("mid", [Term.var("X")])}],
          [Constraint.count(Term.var("X"), Term.var("C"))]
        )
      )

    assert {:error, %ExDatalog.EvaluationError{reason: :timeout}} =
             ExDatalog.materialize(program, timeout_ms: 40, callback_timeout_ms: 1000)

    assert {:partial, knowledge, error} =
             ExDatalog.materialize(program,
               timeout_ms: 40,
               callback_timeout_ms: 1000,
               on_incomplete: :partial
             )

    assert error.reason == :timeout
    assert knowledge.stats.completeness == :partial

    refute match?(
             {:ok, _},
             ExDatalog.materialize(program, timeout_ms: 40, callback_timeout_ms: 1000)
           )
  end

  defmodule Slow do
    def wait(_x) do
      Process.sleep(200)
      true
    end
  end

  defmodule BadOut do
    def weird(_x), do: 1.5
  end

  test "an invalid callback output type is rejected" do
    program =
      Program.new()
      |> Program.add_relation("src", [:atom])
      |> Program.add_relation("out", [:any])
      |> Program.add_fact("src", [:a])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("Y")]),
          [
            {:positive, Atom.new("src", [Term.var("X")])},
            {:callback, Callback.new(BadOut, :weird, [Term.var("X")], Term.var("Y"))}
          ]
        )
      )

    assert {:error, %ExDatalog.EvaluationError{reason: reason}} = ExDatalog.materialize(program)
    assert reason in [:callback_result, :type_mismatch]
  end

  test "aggregate join fan-out counts every joined row" do
    program =
      Program.new()
      |> Program.add_relation("left", [:atom, :atom])
      |> Program.add_relation("right", [:atom, :atom])
      |> Program.add_relation("n", [:atom, :integer])
      |> Program.add_fact("left", [:k, :a])
      |> Program.add_fact("left", [:k, :b])
      |> Program.add_fact("right", [:k, :x])
      |> Program.add_fact("right", [:k, :y])
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("n", [Term.var("K"), Term.var("C")]),
          [
            {:positive, Atom.new("left", [Term.var("K"), Term.var("L")])},
            {:positive, Atom.new("right", [Term.var("K"), Term.var("R")])}
          ],
          [Constraint.count(Term.var("L"), Term.var("C"))]
        )
        | group_by: ["K"]
      })

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert {:k, 4} in Knowledge.get(knowledge, "n")
  end

  test "multiple aggregates match equivalent separate rules" do
    facts = fn program ->
      program
      |> Program.add_fact("item", [:a, 1])
      |> Program.add_fact("item", [:a, 3])
      |> Program.add_fact("item", [:b, 2])
    end

    combined =
      Program.new()
      |> Program.add_relation("item", [:atom, :integer])
      |> Program.add_relation("stats", [:atom, :integer, :integer])
      |> facts.()
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("stats", [Term.var("K"), Term.var("C"), Term.var("S")]),
          [{:positive, Atom.new("item", [Term.var("K"), Term.var("X")])}],
          [
            Constraint.count(Term.var("X"), Term.var("C")),
            Constraint.sum(Term.var("X"), Term.var("S"))
          ]
        )
        | group_by: ["K"]
      })

    separate =
      Program.new()
      |> Program.add_relation("item", [:atom, :integer])
      |> Program.add_relation("counts", [:atom, :integer])
      |> Program.add_relation("sums", [:atom, :integer])
      |> facts.()
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("counts", [Term.var("K"), Term.var("C")]),
          [{:positive, Atom.new("item", [Term.var("K"), Term.var("X")])}],
          [Constraint.count(Term.var("X"), Term.var("C"))]
        )
        | group_by: ["K"]
      })
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("sums", [Term.var("K"), Term.var("S")]),
          [{:positive, Atom.new("item", [Term.var("K"), Term.var("X")])}],
          [Constraint.sum(Term.var("X"), Term.var("S"))]
        )
        | group_by: ["K"]
      })

    {:ok, both} = ExDatalog.materialize(combined)
    {:ok, split} = ExDatalog.materialize(separate)

    joined =
      MapSet.new(Knowledge.get(both, "stats"), fn {k, c, s} -> {k, c, s} end)

    expected =
      for {k, c} <- Knowledge.get(split, "counts"),
          {^k, s} <- Knowledge.get(split, "sums"),
          into: MapSet.new() do
        {k, c, s}
      end

    assert joined == expected
  end

  test "avg of a single integer is that integer as a Decimal" do
    program =
      Program.new()
      |> Program.add_relation("n", [:integer])
      |> Program.add_relation("mean", [:decimal])
      |> Program.add_fact("n", [7])
      |> Program.add_rule(
        Rule.new(
          Atom.new("mean", [Term.var("M")]),
          [{:positive, Atom.new("n", [Term.var("X")])}],
          [Constraint.avg(Term.var("X"), Term.var("M"))]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert {Value.canonical(Decimal.new("7"))} in Knowledge.get(knowledge, "mean")
  end

  test "count_distinct treats canonical Decimal forms as one value" do
    program =
      Program.new()
      |> Program.add_relation("n", [:decimal])
      |> Program.add_relation("d", [:integer])
      |> Program.add_fact("n", [Decimal.new("1.0")])
      |> Program.add_fact("n", [Decimal.new("1.00")])
      |> Program.add_fact("n", [Decimal.new("2")])
      |> Program.add_rule(
        Rule.new(
          Atom.new("d", [Term.var("C")]),
          [{:positive, Atom.new("n", [Term.var("X")])}],
          [Constraint.count_distinct(Term.var("X"), Term.var("C"))]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert {2} in Knowledge.get(knowledge, "d")
  end

  test "abduction hypotheses match an independent exhaustive search" do
    program = AbductionSpike.eligibility_program()
    abducibles = AbductionSpike.eligibility_abducibles()
    result = AbductionSpike.abduce(program, {"eligible", {:alice}}, abducibles: abducibles)

    universe =
      abducibles
      |> Enum.flat_map(fn {rel, tuples} -> Enum.map(tuples, &{rel, &1}) end)
      |> Enum.sort()

    subsets =
      Enum.reduce(universe, [MapSet.new()], fn item, acc ->
        acc ++ Enum.map(acc, &MapSet.put(&1, item))
      end)

    holds? = fn facts ->
      overlay =
        Enum.reduce(facts, program, fn {rel, tuple}, acc ->
          Program.add_fact(acc, rel, Tuple.to_list(tuple))
        end)

      {:ok, knowledge} = ExDatalog.materialize(overlay)
      {:alice} in Knowledge.get(knowledge, "eligible")
    end

    successful = Enum.filter(subsets, holds?)

    minimal =
      successful
      |> Enum.reject(fn set ->
        Enum.any?(successful, fn other -> other != set and MapSet.subset?(other, set) end)
      end)
      |> MapSet.new()

    assert MapSet.new(result.hypotheses) == minimal
  end
end
