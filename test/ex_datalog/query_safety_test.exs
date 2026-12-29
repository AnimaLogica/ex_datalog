defmodule ExDatalog.QuerySafetyTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Program, Query, Rule, Term}

  @backends [ExDatalog.Storage.Map, ExDatalog.Storage.ETS]

  defp tainted_program do
    Program.new()
    |> Program.add_relation("deleg", [:atom, :atom])
    |> Program.add_relation("reach", [:atom, :atom])
    |> Program.add_relation("tainted", [:atom])
    |> Program.add_relation("user", [:atom])
    |> Program.add_fact("deleg", [:a, :b])
    |> Program.add_fact("deleg", [:b, :c])
    |> Program.add_fact("deleg", [:x, :y])
    |> Program.add_fact("user", [:a])
    |> Program.add_fact("user", [:b])
    |> Program.add_fact("user", [:x])
    |> Program.add_rule(
      Rule.new(
        Atom.new("reach", [Term.var("X"), Term.var("Y")]),
        [{:positive, Atom.new("deleg", [Term.var("X"), Term.var("Y")])}]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("reach", [Term.var("X"), Term.var("Z")]),
        [
          {:positive, Atom.new("deleg", [Term.var("X"), Term.var("Y")])},
          {:positive, Atom.new("reach", [Term.var("Y"), Term.var("Z")])}
        ]
      )
    )
    |> Program.add_rule(
      Rule.new(
        Atom.new("tainted", [Term.var("X")]),
        [{:positive, Atom.new("reach", [Term.var("X"), Term.wildcard()])}]
      )
    )
  end

  defp untainted_query do
    Query.new(
      find: ["U"],
      body: [
        {:positive, Atom.new("user", [Term.var("U")])},
        {:negative, Atom.new("tainted", [Term.var("U")])}
      ]
    )
  end

  defp tainted_query do
    Query.new(
      find: ["U"],
      body: [{:positive, Atom.new("tainted", [Term.var("U")])}]
    )
  end

  test "full materialization of the tainted program leaves no untainted users" do
    {:ok, rows} = ExDatalog.query(tainted_program(), untainted_query(), %{})
    assert rows == MapSet.new()
  end

  for backend <- @backends do
    test "magic-set snapshots reject queries over derived relations on #{inspect(backend)}" do
      {:ok, knowledge} =
        ExDatalog.materialize(tainted_program(),
          storage: unquote(backend),
          strategy: :magic_sets,
          goal: {"reach", [:a, :_]}
        )

      assert knowledge.stats.strategy_effective == :magic_sets

      assert {:error,
              %ExDatalog.EvaluationError{
                reason: :incomplete_snapshot,
                detail: :goal_scoped_snapshot
              }} = ExDatalog.query(knowledge, untainted_query(), %{})

      assert {:error,
              %ExDatalog.EvaluationError{
                reason: :incomplete_snapshot,
                detail: :goal_scoped_snapshot
              }} = ExDatalog.query(knowledge, tainted_query(), %{})
    end
  end

  test "query/4 rejects magic-set and goal options for a program source" do
    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_option}} =
             ExDatalog.query(tainted_program(), untainted_query(), %{},
               strategy: :magic_sets,
               goal: {"reach", [:a, :_]}
             )

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_option}} =
             ExDatalog.query(tainted_program(), untainted_query(), %{}, goal: {"reach", [:a, :_]})
  end

  test "a magic-set request that falls back to semi-naive still allows unrelated queries" do
    program =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_relation("label", [:atom])
      |> Program.add_fact("edge", [:a, :b])
      |> Program.add_fact("label", [:ok])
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

    {:ok, knowledge} =
      ExDatalog.materialize(program, strategy: :magic_sets, goal: {"path", [:a, :_]})

    assert knowledge.stats.strategy_effective == :semi_naive

    query =
      Query.new(find: ["L"], body: [{:positive, Atom.new("label", [Term.var("L")])}])

    assert {:ok, MapSet.new([{:ok}])} == ExDatalog.query(knowledge, query, %{})
  end

  for backend <- @backends do
    test "unknown snapshot relations are errors on #{inspect(backend)}" do
      {:ok, knowledge} =
        ExDatalog.materialize(tainted_program(), storage: unquote(backend))

      positive =
        Query.new(find: ["X"], body: [{:positive, Atom.new("revokd", [Term.var("X")])}])

      negative =
        Query.new(
          find: ["U"],
          body: [
            {:positive, Atom.new("user", [Term.var("U")])},
            {:negative, Atom.new("revokd", [Term.var("U")])}
          ]
        )

      wrong_arity =
        Query.new(
          find: ["X"],
          body: [{:positive, Atom.new("user", [Term.var("X"), Term.var("Y")])}]
        )

      assert {:error,
              %ExDatalog.EvaluationError{
                reason: :invalid_query,
                detail: {:unknown_relation, "revokd"}
              }} =
               ExDatalog.query(knowledge, positive, %{})

      assert {:error,
              %ExDatalog.EvaluationError{
                reason: :invalid_query,
                detail: {:unknown_relation, "revokd"}
              }} =
               ExDatalog.query(knowledge, negative, %{})

      assert {:error, %ExDatalog.EvaluationError{reason: :invalid_query}} =
               ExDatalog.query(knowledge, wrong_arity, %{})
    end
  end

  test "unknown program relations and wrong arity are errors" do
    program = tainted_program()

    positive =
      Query.new(find: ["X"], body: [{:positive, Atom.new("revokd", [Term.var("X")])}])

    wrong_arity =
      Query.new(
        find: ["X"],
        body: [{:positive, Atom.new("user", [Term.var("X"), Term.var("Y")])}]
      )

    assert {:error,
            %ExDatalog.EvaluationError{
              reason: :invalid_query,
              detail: {:unknown_relation, "revokd"}
            }} =
             ExDatalog.query(program, positive, %{})

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_query}} =
             ExDatalog.query(program, wrong_arity, %{})
  end

  test "query/4 rejects on_incomplete: :partial before evaluation" do
    handler = {__MODULE__, :partial, self()}

    :telemetry.attach(
      handler,
      [:ex_datalog, :query, :start],
      fn _event, _measurements, _metadata, pid -> send(pid, :query_start) end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:error,
            %ExDatalog.EvaluationError{
              reason: :invalid_option,
              detail: {:invalid_option, :on_incomplete, :partial}
            }} =
             ExDatalog.query(tainted_program(), untainted_query(), %{}, on_incomplete: :partial)

    refute_received :query_start
  end

  test "unknown parameter types are invalid queries" do
    query =
      Query.new(
        params: [{"who", :float}],
        find: ["Y"],
        body: [{:positive, Atom.new("user", [{:param, "who"}])}]
      )

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_query}} =
             ExDatalog.Query.validate(query)
  end

  defmodule NoQuerySchema do
    use ExDatalog.Schema

    relation :parent do
      field(:parent, :atom)
      field(:child, :atom)
    end

    fact(parent(:alice, :bob))
  end

  test "a schema with no queries still exposes query/3" do
    {:ok, knowledge} = NoQuerySchema.materialize()

    assert_raise ArgumentError, ~r/unknown query/, fn ->
      NoQuerySchema.query(:missing, knowledge, %{})
    end
  end

  defmodule OptsSchema do
    use ExDatalog.Schema

    relation :parent do
      field(:parent, :atom)
      field(:child, :atom)
    end

    fact(parent(:alice, :bob))

    query :kids, [:who] do
      find(Y)

      where do
        parent(Who, Y)
        eq(Who, param(:who))
      end
    end
  end

  test "generated query/3 forwards options" do
    {:ok, knowledge} = OptsSchema.materialize()

    assert {:ok, MapSet.new([{:bob}])} ==
             OptsSchema.query(:kids, knowledge, %{who: :alice}, storage: ExDatalog.Storage.ETS)

    assert {:error, %ExDatalog.EvaluationError{reason: :invalid_option}} =
             OptsSchema.query(:kids, knowledge, %{who: :alice}, on_incomplete: :partial)
  end

  test "duplicate query names are a compile error" do
    assert_raise ExDatalog.DSL.CompileError, ~r/duplicate query name/, fn ->
      Code.compile_string("""
      defmodule DuplicateQuerySchema#{System.unique_integer([:positive])} do
        use ExDatalog.Schema

        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end

        query :kids do
          find(Y)
          where(parent(:alice, Y))
        end

        query :kids do
          find(Y)
          where(parent(:bob, Y))
        end
      end
      """)
    end
  end

  test "query options must be a keyword list" do
    query =
      ExDatalog.Query.new(
        find: ["X"],
        body: [{:positive, ExDatalog.Atom.new("p", [ExDatalog.Term.var("X")])}]
      )

    program = ExDatalog.Program.new() |> ExDatalog.Program.add_relation("p", [:atom])

    for opts <- [%{explain: true}, [:explain]] do
      assert {:error, %ExDatalog.EvaluationError{reason: :invalid_option}} =
               ExDatalog.query(program, query, %{}, opts)
    end
  end
end
