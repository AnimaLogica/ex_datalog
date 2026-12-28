defmodule ExDatalog do
  @moduledoc """
  ExDatalog — a pure Elixir Datalog engine.

  ## Overview

  ExDatalog implements a bottom-up Datalog evaluation engine with
  semi-naive fixpoint computation. Programs are built using a
  builder API, validated, compiled to an intermediate representation,
  and evaluated by a pluggable engine backend.

  ## Quick Start

       alias ExDatalog
       alias ExDatalog.{Program, Rule, Atom, Term}

       {:ok, knowledge} =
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
         |> ExDatalog.materialize()

  ## Pipeline

  The evaluation pipeline is:

  1. `ExDatalog.Program` — builder API
  2. `ExDatalog.Validator` — structural + semantic validation
  3. `ExDatalog.Compiler` — AST to IR
  4. `ExDatalog.Engine` — pluggable evaluation backend
  5. `ExDatalog.Knowledge` — the knowledge base produced by evaluation

  Each step can be invoked individually:

       {:ok, validated} = ExDatalog.validate(program)
       {:ok, ir}        = ExDatalog.compile(program)
       {:ok, knowledge}  = ExDatalog.evaluate(ir, [])

  ## Options

  `materialize/2` and `evaluate/2` accept:

   - `engine` — backend module (default: `ExDatalog.Engine.Naive`)
   - `storage` — storage module (default: `ExDatalog.Storage.Map`)
   - `max_iterations` — fixpoint iteration limit (default: 10_000)
   - `timeout_ms` — wall-clock timeout in milliseconds (default: 30_000)
   - `strategy` — `:semi_naive` (default) or `:magic_sets`
   - `goal` — `{relation_name, pattern}` used as the magic-sets goal
     (when `strategy: :magic_sets`) and as a post-materialization filter
     (default: `nil`). See `materialize/2` for details.
   - `explain` — enable provenance tracking (default: `false`)

  If `max_iterations` or `timeout_ms` is hit, materialization fails closed
  and returns `{:error, error}`. Pass `on_incomplete: :partial` to receive
  `{:partial, knowledge, error}` instead. A successful fixpoint returns
  `{:ok, knowledge}` with `stats.termination == :fixpoint`.
  """

  alias ExDatalog.{Program, Validator}

  @doc """
  Creates a new, empty Datalog program.

  Delegates to `ExDatalog.Program.new/0`.

  ## Examples

       iex> ExDatalog.new()
       %ExDatalog.Program{relations: %{}, facts: [], rules: []}

       iex> alias ExDatalog.Program
       iex> ExDatalog.new() |> Program.add_relation("edge", [:atom, :atom])
       %ExDatalog.Program{relations: %{"edge" => %{arity: 2, types: [:atom, :atom]}}, facts: [], rules: []}

  """
  @spec new() :: Program.t()
  defdelegate new(), to: Program

  @doc """
  Validates a program, returning structural and semantic errors.

  Returns `{:ok, program}` if valid, `{:error, errors}` otherwise.
  `errors` is a list of `ExDatalog.Validator.Error.t()`.

  Structural checks (Phase 1):
  - Relation references exist.
  - Arities match declared schemas.
  - Terms are valid.

  Semantic checks (Phase 2):
  - Variable safety and range restriction.
  - Constraint binding and ordering.
  - Stratified negation.

  ## Examples

       iex> alias ExDatalog.Program
       iex> program = Program.new() |> Program.add_relation("edge", [:atom, :atom])
       iex> {:ok, validated} = ExDatalog.validate(program)
       iex> is_struct(validated, ExDatalog.Program)
       true

  """
  @spec validate(Program.t()) :: {:ok, Program.t()} | {:error, [Validator.Error.t()]}
  def validate(%Program{} = program) do
    Validator.validate(program)
  end

  def validate({:error, _} = error), do: error

  @doc """
  Compiles a validated program to an engine-neutral IR.

  Runs validation first. Returns `{:ok, %ExDatalog.IR{}}` or
  `{:error, errors}`.

  The IR is deterministic: the same program always produces the same IR.
  Rules are sorted by `(stratum, relation_name, rule_id)`. Facts are sorted
  by `(relation_name, values)`. Relations are sorted by name.

  ## Examples

       iex> alias ExDatalog.{Program, Rule, Atom, Term}
       iex> program =
       ...>   Program.new()
       ...>   |> Program.add_relation("edge", [:atom, :atom])
       ...>   |> Program.add_relation("path", [:atom, :atom])
       ...>   |> Program.add_rule(
       ...>     Rule.new(
       ...>       Atom.new("path", [Term.var("X"), Term.var("Y")]),
       ...>       [{:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}]
       ...>     )
       ...>   )
       iex> {:ok, ir} = ExDatalog.compile(program)
       iex> length(ir.rules) == 1 and length(ir.relations) == 2
       true
       true

  """
  @spec compile(Program.t()) :: {:ok, ExDatalog.IR.t()} | {:error, [Validator.Error.t()]}
  def compile(%Program{} = program) do
    ExDatalog.Compiler.compile(program)
  end

  def compile({:error, _} = error), do: error

  @doc """
  Evaluates a compiled IR program against a backend engine.

  Returns `{:ok, ExDatalog.Knowledge.t()}` when evaluation reaches a
  fixpoint, `{:partial, knowledge, error}` when `on_incomplete: :partial`
  is set and evaluation stops early, or `{:error, reason}` otherwise.

  ## Options

  - `:engine` — backend module (default: `ExDatalog.Engine.Naive`)
  - `:storage` — storage module (default: `ExDatalog.Storage.Map`)
  - `:max_iterations` — fixpoint iteration limit (default: 10_000)
  - `:timeout_ms` — wall-clock timeout in ms for the whole evaluation
    (default: 30_000)
  - `:on_incomplete` — `:error` (default) or `:partial`
  - `:callback_error` — `:error` (default) or `:filter`
  """
  @spec evaluate(ExDatalog.IR.t(), keyword()) ::
          {:ok, ExDatalog.Knowledge.t()}
          | {:partial, ExDatalog.Knowledge.t(), ExDatalog.EvaluationError.t()}
          | {:error, term()}
  def evaluate(%ExDatalog.IR{} = ir, opts \\ []) do
    engine = Keyword.get(opts, :engine, ExDatalog.Engine.Naive)
    engine.evaluate(ir, Keyword.delete(opts, :engine))
  end

  @doc """
  One-shot: validate, compile, and materialize a program.

  Equivalent to `validate/1` → `compile/1` → `evaluate/2`.

  Returns `{:ok, ExDatalog.Knowledge.t()}`, `{:partial, knowledge, error}`,
  or `{:error, reason}`.

  ## Aggregate input types

  `count` and `count_distinct` accept any supported ground value. `sum`,
  `min`, `max`, and `avg` accept integers or Decimals of one numeric domain.
  Mixed integer and Decimal inputs are rejected. `avg` returns a Decimal.
  A rule may compute several aggregates. See `docs/constraints.md`.

  ## Options

  See `evaluate/2` for available options, plus:

  - `:goal` — `{relation, pattern}` used both as the magic-sets goal
    (when `strategy: :magic_sets`) and as a post-materialization filter
    (default: `nil`). When set, the knowledge base's `relations` map contains
    only the matching tuples for the specified relation. The pattern uses `:_`
    as a wildcard, matching `Knowledge.match/3`.

  ## Examples

       iex> alias ExDatalog.{Program, Rule, Atom, Term}
       iex> program =
       ...>   Program.new()
       ...>   |> Program.add_relation("parent", [:atom, :atom])
       ...>   |> Program.add_fact("parent", [:alice, :bob])
       iex> {:ok, knowledge} = ExDatalog.materialize(program)
       iex> ExDatalog.Knowledge.size(knowledge, "parent")
       1

  """
  @spec materialize(Program.t(), keyword()) ::
          {:ok, ExDatalog.Knowledge.t()}
          | {:partial, ExDatalog.Knowledge.t(), ExDatalog.EvaluationError.t()}
          | {:error, [Validator.Error.t()] | term()}
  def materialize(program, opts \\ [])

  def materialize(%Program{} = program, opts) do
    goal = Keyword.get(opts, :goal, nil)

    with {:ok, validated} <- validate(program),
         {:ok, ir} <- ExDatalog.Compiler.compile(validated) do
      case evaluate(ir, opts) do
        {:ok, knowledge} -> {:ok, apply_goal(knowledge, goal)}
        {:partial, knowledge, reason} -> {:partial, apply_goal(knowledge, goal), reason}
        {:error, _} = error -> error
      end
    end
  end

  def materialize({:error, _} = error, _opts), do: error

  @doc """
  Runs a parameterized conjunctive query.

  `source` is a `Program` or a complete `Knowledge` snapshot. Returns
  `{:ok, MapSet.t()}` or `{:error, error}`. Results are an unordered set.
  """
  @spec query(Program.t() | ExDatalog.Knowledge.t(), ExDatalog.Query.t(), map(), keyword()) ::
          {:ok, MapSet.t()} | {:error, term()}
  def query(source, %ExDatalog.Query{} = query, params, opts \\ []) when is_map(params) do
    start = System.monotonic_time()
    :telemetry.execute([:ex_datalog, :query, :start], %{count: 1}, %{arity: length(query.find)})

    result =
      with {:ok, rule, _find} <- ExDatalog.Query.bind(query, params),
           {:ok, program} <- query_program(source, query, rule),
           {:ok, knowledge} <- materialize(program, opts) do
        {:ok, ExDatalog.Knowledge.get(knowledge, ExDatalog.Query.synthetic_relation())}
      end

    duration = System.monotonic_time() - start

    case result do
      {:ok, rows} ->
        :telemetry.execute(
          [:ex_datalog, :query, :stop],
          %{duration: duration, count: MapSet.size(rows)},
          %{arity: length(query.find)}
        )

      {:error, error} ->
        :telemetry.execute(
          [:ex_datalog, :query, :exception],
          %{duration: duration},
          %{arity: length(query.find), reason: error_reason(error)}
        )
    end

    result
  end

  defp error_reason(%ExDatalog.EvaluationError{reason: reason}), do: reason
  defp error_reason(_), do: :error

  defp query_program(%Program{} = program, query, rule) do
    needed = query_relations(query)

    if Enum.any?(needed, &String.starts_with?(&1, "__")) do
      {:error, %ExDatalog.EvaluationError{reason: :invalid_option, detail: :reserved_relation}}
    else
      types = List.duplicate(:any, length(query.find))

      program =
        program
        |> Program.add_internal_relation(ExDatalog.Query.synthetic_relation(), types)
        |> Program.add_rule(rule)

      case program do
        {:error, _} = err -> err
        prog -> {:ok, prog}
      end
    end
  end

  defp query_program(%ExDatalog.Knowledge{} = knowledge, query, rule) do
    cond do
      knowledge.stats[:completeness] == :partial or knowledge.stats.termination != :fixpoint ->
        {:error,
         %ExDatalog.EvaluationError{reason: :invalid_option, detail: :incomplete_snapshot}}

      goal_scoped_incomplete?(knowledge, query_relations(query)) ->
        {:error,
         %ExDatalog.EvaluationError{reason: :invalid_option, detail: :goal_scoped_snapshot}}

      true ->
        schemas = knowledge.schemas || %{}

        program =
          Enum.reduce(query_relations(query), Program.new(), fn rel, acc ->
            schema =
              Map.get(schemas, rel, %{types: List.duplicate(:any, relation_arity(knowledge, rel))})

            Program.add_relation(acc, rel, schema.types)
          end)

        program = load_snapshot_facts(program, knowledge, query_relations(query))

        query_program(program, query, rule)
    end
  end

  defp load_snapshot_facts(program, knowledge, relations) do
    Enum.reduce(relations, program, fn rel, acc ->
      knowledge
      |> ExDatalog.Knowledge.get(rel)
      |> Enum.reduce(acc, &Program.add_fact(&2, rel, Tuple.to_list(&1)))
    end)
  end

  defp goal_scoped_incomplete?(knowledge, relations) do
    case knowledge.stats[:scope] do
      {:goal, goal_rel} -> goal_rel in relations
      _ -> false
    end
  end

  defp relation_arity(knowledge, rel) do
    case knowledge |> ExDatalog.Knowledge.get(rel) |> MapSet.to_list() do
      [tuple | _] -> tuple_size(tuple)
      [] -> 1
    end
  end

  defp query_relations(%ExDatalog.Query{body: body}) do
    body
    |> Enum.flat_map(fn
      {:positive, %{relation: rel}} -> [rel]
      {:negative, %{relation: rel}} -> [rel]
      _ -> []
    end)
    |> Enum.uniq()
  end

  defp apply_goal(knowledge, nil) do
    put_scope(knowledge, :global, nil)
  end

  defp apply_goal(knowledge, {relation, pattern}) do
    matched = ExDatalog.Knowledge.match(knowledge, relation, pattern)

    knowledge
    |> Map.put(:relations, Map.put(knowledge.relations, relation, matched))
    |> put_scope({:goal, relation}, {relation, pattern})
  end

  defp put_scope(knowledge, scope, goal) do
    stats =
      knowledge.stats
      |> Map.put(:scope, scope)
      |> Map.put(:goal, goal)

    %{knowledge | stats: stats}
  end
end
