defmodule ExDatalog.EngineRuntimeTest do
  use ExUnit.Case, async: false

  alias ExDatalog.{Atom, Callback, Constraint, Knowledge, Program, Rule, Term}

  @backends [ExDatalog.Storage.Map, ExDatalog.Storage.ETS]

  defmodule Slow do
    def ok?(_x) do
      Process.sleep(80)
      true
    end

    def slow_true(_x) do
      Process.sleep(200)
      true
    end

    def boom(_x), do: raise("callback exploded")
  end

  defp chain_program do
    program =
      Program.new()
      |> Program.add_relation("e", [:integer, :integer])
      |> Program.add_relation("r", [:integer, :integer])

    program =
      Enum.reduce(0..4, program, fn n, acc ->
        Program.add_fact(acc, "e", [n, n + 1])
      end)

    program
    |> Program.add_rule(
      Rule.new(
        Atom.new("r", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("e", [Term.var("X"), Term.var("Y")])}]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("r", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("e", [Term.var("X"), Term.var("Y")])},
          {:positive, Atom.new("r", [Term.var("Y"), Term.var("Z")])},
          {:callback, Callback.new(Slow, :ok?, [Term.var("X")])}
        ]
      )
    )
  end

  for backend <- @backends do
    test "timeout during the extra pass keeps the last finished iteration on #{inspect(backend)}" do
      assert {:partial, knowledge, error} =
               ExDatalog.materialize(chain_program(),
                 storage: unquote(backend),
                 max_iterations: 1,
                 timeout_ms: 60,
                 callback_timeout_ms: 1000,
                 on_incomplete: :partial,
                 explain: true
               )

      assert error.reason == :timeout
      assert knowledge.stats.iterations == 1
      assert MapSet.size(Knowledge.get(knowledge, "r")) == 5
      assert knowledge.provenance.fact_origins["r"] |> map_size() == 5
    end
  end

  test "extra-pass timeout agrees on Map and ETS" do
    opts = [
      max_iterations: 1,
      timeout_ms: 60,
      callback_timeout_ms: 1000,
      on_incomplete: :partial,
      explain: true
    ]

    {:partial, map_k, map_e} =
      ExDatalog.materialize(chain_program(), opts ++ [storage: ExDatalog.Storage.Map])

    {:partial, ets_k, ets_e} =
      ExDatalog.materialize(chain_program(), opts ++ [storage: ExDatalog.Storage.ETS])

    assert Knowledge.get(map_k, "r") == Knowledge.get(ets_k, "r")
    assert map_k.stats.iterations == ets_k.stats.iterations
    assert map_e.reason == ets_e.reason

    assert map_k.provenance.fact_origins == ets_k.provenance.fact_origins
  end

  test "completed_strata is the stratum count on success" do
    program =
      Program.new()
      |> Program.add_relation("p", [:atom])
      |> Program.add_relation("q", [:atom])
      |> Program.add_fact("p", [:a])
      |> Program.add_rule(
        Rule.new(Atom.new("q", [Term.var("X")]), [{:positive, Atom.new("p", [Term.var("X")])}])
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    {:ok, ir} = ExDatalog.compile(program)
    assert knowledge.stats.completed_strata == length(ir.strata)
    assert knowledge.stats.completed_strata > 0
  end

  # The last pass over a cycle derives no new fact, only new derivations of
  # known facts, so counting facts would not notice a lost pass.
  test "an exact iteration limit records every derivation" do
    program =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_fact("edge", [:a, :b])
      |> Program.add_fact("edge", [:b, :c])
      |> Program.add_fact("edge", [:c, :a])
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
            {:positive, Atom.new("path", [Term.var("X"), Term.var("Y")])},
            {:positive, Atom.new("edge", [Term.var("Y"), Term.var("Z")])}
          ]
        )
      )

    {:ok, full} = ExDatalog.materialize(program, explain: true)

    {:ok, limited} =
      ExDatalog.materialize(program, explain: true, max_iterations: full.stats.iterations)

    assert Knowledge.get(limited, "path") == Knowledge.get(full, "path")

    assert Enum.any?(full.provenance.fact_origins["path"], fn {_, list} -> length(list) > 1 end)
    assert limited.provenance.fact_origins == full.provenance.fact_origins
  end

  test "timeout_ms covers all strata together" do
    slow = fn head, source ->
      Rule.new(Atom.new(head, [Term.var("X")]), [
        {:positive, Atom.new(source, [Term.var("X")])},
        {:negative, Atom.new("none", [Term.var("X")])},
        {:callback, Callback.new(Slow, :ok?, [Term.var("X")])}
      ])
    end

    program =
      Enum.reduce(["p", "none", "q", "r"], Program.new(), &Program.add_relation(&2, &1, [:atom]))
      |> Program.add_fact("p", [:a])
      |> Program.add_rule(slow.("q", "p"))
      |> Program.add_rule(slow.("r", "q"))

    # Each callback sleeps 80 ms, so either one fits in the limit, not both.
    assert {:error, %ExDatalog.EvaluationError{reason: :timeout}} =
             ExDatalog.materialize(program, timeout_ms: 120, callback_timeout_ms: 1000)
  end

  describe "error context" do
    defp failing_program(source_rules) do
      program =
        Enum.reduce(["p", "s0", "s1", "s2", "none"], Program.new(), fn name, acc ->
          Program.add_relation(acc, name, [:any])
        end)
        |> Program.add_relation("out", [:integer])
        |> Program.add_fact("p", [:a])

      Enum.reduce(source_rules, program, &Program.add_rule(&2, &1))
    end

    defp copy(head, source, extra \\ []) do
      Rule.new(
        Atom.new(head, [Term.var("X")]),
        [{:positive, Atom.new(source, [Term.var("X")])} | extra]
      )
    end

    test "names the stratum, the rule, and the iterations that finished" do
      # The copies run in earlier iterations than the rule that fails.
      program =
        failing_program([
          copy("s0", "p"),
          copy("s1", "s0"),
          copy("s2", "s1"),
          copy("out", "s2", [{:negative, Atom.new("none", [Term.var("X")])}])
        ])

      {:ok, ir} = ExDatalog.compile(program)
      failing = Enum.find(ir.rules, &(&1.head.relation == "out"))

      for explain? <- [false, true] do
        assert {:error, error} = ExDatalog.materialize(program, explain: explain?)
        assert error.reason == :type_mismatch
        assert error.stratum == failing.stratum
        assert error.rule_id == failing.id
        assert error.iterations > 0
        assert is_integer(error.elapsed_ms)
      end
    end

    test "a first-pass failure reports zero finished iterations" do
      assert {:error, %{reason: :type_mismatch, iterations: 0}} =
               ExDatalog.materialize(failing_program([copy("out", "p")]))
    end

    test "a failure in the second pass of a recursive stratum reports one iteration" do
      # Pass one derives `s0` from `p`. Pass two fails on `out`.
      program =
        failing_program([copy("s0", "p"), copy("out", "s0"), copy("s0", "out")])

      assert {:error, %{reason: :type_mismatch, iterations: 1}} =
               ExDatalog.materialize(program)
    end

    test "evaluation leaves nothing in the caller's process dictionary" do
      # Restoring the Decimal context stores it, so set it first.
      Decimal.Context.set(Decimal.Context.get())
      before = Process.get() |> Enum.sort()
      assert {:error, _} = ExDatalog.materialize(failing_program([copy("out", "p")]))
      assert {:ok, _} = ExDatalog.materialize(failing_program([copy("s0", "p")]))
      assert Process.get() |> Enum.sort() == before
    end
  end

  defp attach(events) do
    parent = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach_many(
      id,
      events,
      fn event, measurements, metadata, _ ->
        send(parent, {:telemetry, event, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp collect(acc \\ []) do
    receive do
      {:telemetry, event, measurements, metadata} ->
        collect([{event, measurements, metadata} | acc])
    after
      20 -> Enum.reverse(acc)
    end
  end

  test "fixpoint closes materialize.start with stop" do
    attach([
      [:ex_datalog, :materialize, :start],
      [:ex_datalog, :materialize, :stop],
      [:ex_datalog, :materialize, :exception]
    ])

    program =
      Program.new()
      |> Program.add_relation("p", [:atom])
      |> Program.add_fact("p", [:a])

    assert {:ok, _} = ExDatalog.materialize(program)
    events = collect() |> Enum.map(&elem(&1, 0))
    assert Enum.count(events, &(&1 == [:ex_datalog, :materialize, :start])) == 1
    assert Enum.count(events, &(&1 == [:ex_datalog, :materialize, :stop])) == 1
    refute [:ex_datalog, :materialize, :exception] in events
  end

  test "callback failure closes the span with exception and no fact values" do
    attach([
      [:ex_datalog, :materialize, :start],
      [:ex_datalog, :materialize, :stop],
      [:ex_datalog, :materialize, :exception],
      [:ex_datalog, :callback, :failure]
    ])

    program =
      Program.new()
      |> Program.add_relation("p", [:atom])
      |> Program.add_relation("q", [:atom])
      |> Program.add_fact("p", [:secret_fact])
      |> Program.add_rule(
        Rule.new(
          Atom.new("q", [Term.var("X")]),
          [
            {:positive, Atom.new("p", [Term.var("X")])},
            {:callback, Callback.new(Slow, :boom, [Term.var("X")])}
          ]
        )
      )

    assert {:error, %ExDatalog.EvaluationError{} = error} = ExDatalog.materialize(program)
    assert error.stratum != nil
    assert error.elapsed_ms != nil

    events = collect()
    names = Enum.map(events, &elem(&1, 0))
    assert [:ex_datalog, :callback, :failure] in names
    assert [:ex_datalog, :materialize, :exception] in names
    refute [:ex_datalog, :materialize, :stop] in names

    {_event, _meas, meta} =
      Enum.find(events, fn {event, _, _} -> event == [:ex_datalog, :materialize, :exception] end)

    assert meta.reason == :callback_exception
    refute inspect(meta) =~ "secret_fact"
  end

  test "type mismatch emits exception without the value" do
    attach([[:ex_datalog, :materialize, :exception], [:ex_datalog, :materialize, :stop]])

    program =
      Program.new()
      |> Program.add_relation("src", [:any])
      |> Program.add_relation("out", [:integer])
      |> Program.add_fact("src", ["hidden"])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("X")]),
          [{:positive, Atom.new("src", [Term.var("X")])}]
        )
      )

    assert {:error, %ExDatalog.EvaluationError{reason: :type_mismatch}} =
             ExDatalog.materialize(program)

    events = collect()

    {_e, _m, meta} =
      Enum.find(events, fn {event, _, _} -> event == [:ex_datalog, :materialize, :exception] end)

    assert meta.reason == :type_mismatch
    refute inspect(meta) =~ "hidden"
  end

  defp ets_count, do: length(:ets.all())

  for backend <- @backends do
    test "join timeout on #{inspect(backend)}" do
      before = ets_count()

      program =
        Program.new()
        |> Program.add_relation("a", [:integer])
        |> Program.add_relation("b", [:integer])
        |> Program.add_relation("c", [:integer, :integer])

      program =
        Enum.reduce(1..250, program, fn i, acc ->
          acc |> Program.add_fact("a", [i]) |> Program.add_fact("b", [i])
        end)

      program =
        Program.add_rule(
          program,
          Rule.new(
            Atom.new("c", [Term.var("X"), Term.var("Y")]),
            [
              {:positive, Atom.new("a", [Term.var("X")])},
              {:positive, Atom.new("b", [Term.var("Y")])}
            ]
          )
        )

      started = System.monotonic_time(:millisecond)

      assert {:error, %ExDatalog.EvaluationError{reason: :timeout}} =
               ExDatalog.materialize(program, storage: unquote(backend), timeout_ms: 1)

      assert System.monotonic_time(:millisecond) - started < 5_000
      if unquote(backend) == ExDatalog.Storage.ETS, do: assert(ets_count() <= before)
    end

    test "negation timeout on #{inspect(backend)}" do
      before = ets_count()

      program =
        Program.new()
        |> Program.add_relation("person", [:integer])
        |> Program.add_relation("blocked", [:integer])
        |> Program.add_relation("ok", [:integer])

      program =
        Enum.reduce(1..800, program, fn i, acc ->
          acc |> Program.add_fact("person", [i]) |> Program.add_fact("blocked", [i + 800])
        end)

      program =
        Program.add_rule(
          program,
          Rule.new(
            Atom.new("ok", [Term.var("X")]),
            [
              {:positive, Atom.new("person", [Term.var("X")])},
              {:negative, Atom.new("blocked", [Term.var("X")])}
            ]
          )
        )

      started = System.monotonic_time(:millisecond)

      result = ExDatalog.materialize(program, storage: unquote(backend), timeout_ms: 1)

      case result do
        {:error, %ExDatalog.EvaluationError{reason: :timeout}} -> :ok
        {:ok, _} -> flunk("expected negation workload to hit timeout_ms")
      end

      assert System.monotonic_time(:millisecond) - started < 5_000
      if unquote(backend) == ExDatalog.Storage.ETS, do: assert(ets_count() <= before)
    end

    test "aggregate timeout on #{inspect(backend)}" do
      before = ets_count()

      program =
        Program.new()
        |> Program.add_relation("item", [:integer, :integer])
        |> Program.add_relation("total", [:integer, :integer])

      program =
        Enum.reduce(1..2_000, program, fn i, acc ->
          Program.add_fact(acc, "item", [i, i])
        end)

      program =
        Program.add_rule(
          program,
          Rule.new(
            Atom.new("total", [Term.var("K"), Term.var("N")]),
            [{:positive, Atom.new("item", [Term.var("K"), Term.var("X")])}],
            [Constraint.count(Term.var("X"), Term.var("N"))]
          )
        )

      started = System.monotonic_time(:millisecond)
      result = ExDatalog.materialize(program, storage: unquote(backend), timeout_ms: 1)

      case result do
        {:error, %ExDatalog.EvaluationError{reason: :timeout}} -> :ok
        {:ok, _} -> flunk("expected aggregate workload to hit timeout_ms")
      end

      assert System.monotonic_time(:millisecond) - started < 5_000
      if unquote(backend) == ExDatalog.Storage.ETS, do: assert(ets_count() <= before)
    end

    test "callback timeout uses overall timeout when it expires first on #{inspect(backend)}" do
      before = ets_count()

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
              {:callback, Callback.new(Slow, :slow_true, [Term.var("X")])}
            ]
          )
        )

      started = System.monotonic_time(:millisecond)

      assert {:error, %ExDatalog.EvaluationError{reason: :timeout}} =
               ExDatalog.materialize(program,
                 storage: unquote(backend),
                 timeout_ms: 40,
                 callback_timeout_ms: 1000
               )

      assert System.monotonic_time(:millisecond) - started < 5_000
      if unquote(backend) == ExDatalog.Storage.ETS, do: assert(ets_count() <= before)
    end
  end
end
