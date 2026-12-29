defmodule ExDatalog.Engine.Naive do
  @moduledoc """
  Semi-naive fixpoint evaluation engine.

  Evaluates a compiled IR program stratum by stratum. Within each stratum, it
  iterates until no new facts are derived (fixpoint), using the k-position
  delta algorithm to avoid redundant derivations.

  ## Negation

  Rules with negative body atoms must be stratified: every relation that appears
  under negation must belong to a strictly lower stratum than the rule's head
  relation. The engine validates this invariant before evaluation and returns
  `{:error, reason}` for unstratifiable programs.

  Negative atoms are evaluated against the fully-materialised `full` relation
  snapshot, ensuring correctness under stratified evaluation.

  ## Provenance

  When the `:explain` option is `true`, the result's `provenance` field records
  which rule derived each fact. Base facts (EDB) are attributed as `:base`.
  When `:explain` is `false` (default), provenance tracking is disabled entirely,
  ensuring zero overhead.

  ## Algorithm

  For each stratum:

  1. Load EDB base facts into storage.
  2. `full` ← snapshot of all current facts.
  3. `delta` ← `full` (all EDB facts are "new" on the first iteration).
  4. `old` ← empty (nothing existed "before" iteration 0).
  5. Loop:
     a. Evaluate all stratum rules using k-position delta with `(full, delta, old)`.
     b. Collect newly derived tuples; remove those already in `full`.
     c. If no new tuples: fixpoint reached, stop.
     d. Insert new tuples into storage.
     e. `old` ← `full` (snapshot before this iteration).
     f. `full` ← new snapshot.
     g. `delta` ← `full \ old` (per-relation difference).

  ## Options

  - `:storage` — storage module (default: `ExDatalog.Storage.Map`)
  - `:storage_opts` — keyword list passed to `storage.init/2` (default: `[]`)
  - `:max_iterations` — per-stratum iteration limit (default: `10_000`)
  - `:timeout_ms` — cooperative wall-clock timeout in ms for the whole
    evaluation (default: `30_000`)
  - `:explain` — enable provenance tracking (default: `false`)
  - `:on_incomplete` — `:error` (default) or `:partial`
  - `:callback_error` — `:error` (default) or `:filter`
  - `:callback_timeout_ms` — per-callback wait (default: `100`)
  - `:decimal_precision` — Decimal precision (default: `28`)
  - `:decimal_rounding` — Decimal rounding (default: `:half_even`)
  """

  @behaviour ExDatalog.Engine

  alias ExDatalog.DecimalContext
  alias ExDatalog.Engine.Deadline
  alias ExDatalog.Engine.Evaluator
  alias ExDatalog.IR
  alias ExDatalog.Knowledge

  @default_max_iterations 10_000
  @default_timeout_ms 30_000

  # Where evaluation is, for errors thrown from inside a rule.
  @progress_key :ex_datalog_eval

  @impl ExDatalog.Engine
  @doc """
  Returns the engine's stable identifier, `"naive"`.

  Used for telemetry metadata and engine dispatch.
  """
  @spec name() :: String.t()
  def name, do: "naive"

  @impl ExDatalog.Engine
  @doc """
  Evaluates a compiled IR program to fixpoint.

  Accepts a compiled `IR.t()` struct (from `Compiler.compile/1`) and an
  optional keyword list of options. Returns `{:ok, %Knowledge{}}` on success
  or `{:error, reason}` on failure.

  ## Options

  - `:storage` — storage module (default: `ExDatalog.Storage.Map`)
  - `:storage_opts` — keyword list passed to `storage.init/2` (default: `[]`)
  - `:max_iterations` — per-stratum iteration limit (default: `10_000`)
  - `:timeout_ms` — cooperative wall-clock timeout in ms for the whole
    evaluation (default: `30_000`)
  - `:explain` — enable provenance tracking (default: `false`)
  - `:on_incomplete` — `:error` (default) or `:partial`
  - `:callback_error` — `:error` (default) or `:filter`
  - `:callback_timeout_ms` — per-callback wait (default: `100`)
  - `:decimal_precision` — Decimal precision (default: `28`)
  - `:decimal_rounding` — Decimal rounding (default: `:half_even`)

  See `#{inspect(__MODULE__)}` moduledoc for algorithm details.
  """
  @spec evaluate(IR.t(), keyword()) ::
          {:ok, Knowledge.t()}
          | {:partial, Knowledge.t(), ExDatalog.EvaluationError.t()}
          | {:error, term()}
  def evaluate(%IR{} = ir, opts \\ []) do
    case ExDatalog.Options.validate(opts) do
      {:error, error} ->
        {:error, error}

      :ok ->
        case validate_goal(ir, Keyword.get(opts, :goal)) do
          :ok -> evaluate_validated(ir, opts)
          {:error, error} -> {:error, error}
        end
    end
  end

  defp validate_goal(_ir, nil), do: :ok

  defp validate_goal(%IR{} = ir, {relation, pattern}) do
    case Enum.find(ir.relations, &(&1.name == relation)) do
      nil ->
        {:error,
         %ExDatalog.EvaluationError{
           reason: :invalid_option,
           detail: {:invalid_option, :goal, {relation, pattern}}
         }}

      %{arity: arity} when arity != length(pattern) ->
        {:error,
         %ExDatalog.EvaluationError{
           reason: :invalid_option,
           detail: {:invalid_option, :goal, {relation, pattern}}
         }}

      _ ->
        :ok
    end
  end

  defp evaluate_validated(%IR{} = ir, opts) do
    case Keyword.get(opts, :strategy, :semi_naive) do
      :semi_naive ->
        evaluate_semi_naive(ir, opts)

      :magic_sets ->
        evaluate_magic_sets(ir, opts)
    end
  end

  defp evaluate_magic_sets(%IR{} = ir, opts) do
    case Keyword.get(opts, :goal, nil) do
      nil ->
        # No goal to drive demand; fall back to full evaluation.
        evaluate_semi_naive(ir, opts)

      goal ->
        case ExDatalog.MagicSets.transform(ir, goal) do
          {:ok, transformed_ir} ->
            original = MapSet.new(ir.relations, & &1.name)

            internal =
              transformed_ir.relations
              |> Enum.map(& &1.name)
              |> Enum.reject(&MapSet.member?(original, &1))
              |> MapSet.new()

            evaluate_semi_naive(
              transformed_ir,
              opts
              |> Keyword.put(:strategy_effective, :magic_sets)
              |> Keyword.put(:internal_relations, internal)
            )

          {:fallback, reason} ->
            :telemetry.execute(
              [:ex_datalog, :strategy, :fallback],
              %{count: 1},
              %{reason: reason}
            )

            evaluate_semi_naive(
              ir,
              opts
              |> Keyword.put(:strategy_fallback, reason)
              |> Keyword.put(:strategy_effective, :semi_naive)
            )
        end
    end
  end

  defp evaluate_semi_naive(%IR{} = ir, opts) do
    ExDatalog.Telemetry.emit_start(ir)
    start_time = System.monotonic_time(:microsecond)
    stratum_count = length(ir.strata)

    try do
      case validate_stratification(ir) do
        {:error, _} = err ->
          ExDatalog.Telemetry.emit_stop(start_time, 0, %{}, stratum_count, :unknown)
          err

        :ok ->
          do_evaluate_inner(ir, opts, start_time, stratum_count)
      end
    rescue
      e ->
        ExDatalog.Telemetry.emit_exception(start_time, :error, e, __STACKTRACE__, stratum_count)

        reraise e, __STACKTRACE__
    catch
      kind, reason ->
        ExDatalog.Telemetry.emit_exception(
          start_time,
          kind,
          reason,
          __STACKTRACE__,
          stratum_count
        )

        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp do_evaluate_inner(ir, opts, start_time, stratum_count) do
    storage_mod = Keyword.get(opts, :storage, ExDatalog.Storage.Map)
    storage_opts = Keyword.get(opts, :storage_opts, [])
    max_iterations = Keyword.get(opts, :max_iterations, @default_max_iterations)
    timeout_ms = Keyword.get(opts, :timeout_ms, @default_timeout_ms)
    explain = Keyword.get(opts, :explain, false)
    ir = maybe_unfreshen_wildcards(ir, explain)

    schemas =
      ir.relations
      |> Enum.map(fn %IR.Relation{name: name, arity: arity, types: types} ->
        {name, %{arity: arity, types: types}}
      end)
      |> Map.new()

    deadline = System.monotonic_time(:millisecond) + timeout_ms
    state_key = {:ex_datalog_storage, make_ref()}
    Process.put(state_key, nil)
    Deadline.put(deadline)

    DecimalContext.with_context(opts, fn ->
      try do
        state0 = storage_mod.init(schemas, storage_opts)
        Process.put(state_key, state0)

        constraint_ctx = %ExDatalog.Constraint.Context{
          capabilities: storage_mod.capabilities(state0),
          opts: Keyword.put(opts, :schemas, schemas)
        }

        state0 = load_facts(state0, ir.facts, storage_mod)
        Process.put(state_key, state0)

        base_origins =
          if explain do
            init_base_origins(ir.facts)
          else
            nil
          end

        {state_final, total_iterations, origins, termination, failed_stratum} =
          eval_strata(
            state0,
            ir.strata,
            ir.rules,
            max_iterations,
            storage_mod,
            base_origins,
            constraint_ctx
          )

        Process.put(state_key, state_final)

        result =
          build_result(%{
            state: state_final,
            schemas: schemas,
            storage_mod: storage_mod,
            total_iterations: total_iterations,
            start_time: start_time,
            explain: explain,
            ir: ir,
            origins: origins,
            termination: termination,
            opts: opts,
            failed_stratum: failed_stratum
          })

        caps = storage_mod.capabilities(state_final)

        emit_result_telemetry(
          start_time,
          total_iterations,
          result,
          caps,
          stratum_count
        )

        finish_evaluation(result, termination, failed_stratum, total_iterations, start_time, opts)
      catch
        {:evaluation_error, error} ->
          error = enrich_evaluation_error(error, start_time)

          if error.reason in [:callback_timeout, :callback_exception, :callback_result] do
            :telemetry.execute(
              [:ex_datalog, :callback, :failure],
              %{count: 1},
              %{reason: error.reason}
            )
          end

          ExDatalog.Telemetry.emit_exception(
            start_time,
            :error,
            error.reason,
            [],
            stratum_count
          )

          {:error, error}

        {:eval_timeout} ->
          elapsed_ms = div(System.monotonic_time(:microsecond) - start_time, 1000)
          {:error, %ExDatalog.EvaluationError{reason: :timeout, elapsed_ms: elapsed_ms}}
      after
        Deadline.clear()
        Process.delete(@progress_key)

        case Process.get(state_key) do
          nil -> :ok
          state -> storage_mod.teardown(state)
        end

        Process.delete(state_key)
      end
    end)
  end

  defp finish_evaluation(result, :fixpoint, _stratum, _iterations, _start, _opts) do
    {:ok, result}
  end

  defp finish_evaluation(result, reason, stratum, iterations, start_time, opts) do
    elapsed_ms = System.monotonic_time(:microsecond) - start_time
    elapsed_ms = div(elapsed_ms, 1000)

    error = %ExDatalog.EvaluationError{
      reason: reason,
      stratum: stratum,
      iterations: iterations,
      elapsed_ms: elapsed_ms
    }

    :telemetry.execute(
      [:ex_datalog, :materialize, :incomplete],
      %{iterations: iterations, elapsed_ms: elapsed_ms},
      %{reason: reason, stratum: stratum}
    )

    result = put_in(result.stats[:completeness], :partial)

    case Keyword.get(opts, :on_incomplete, :error) do
      :partial -> {:partial, result, error}
      _ -> {:error, error}
    end
  end

  defp build_result(%{
         state: state,
         schemas: schemas,
         storage_mod: storage_mod,
         total_iterations: total_iterations,
         start_time: start_time,
         explain: explain,
         ir: ir,
         origins: origins,
         termination: termination,
         opts: opts,
         failed_stratum: failed_stratum
       }) do
    duration_us = System.monotonic_time(:microsecond) - start_time

    relation_sizes =
      schemas
      |> Map.keys()
      |> Enum.map(fn name -> {name, storage_mod.size(state, name)} end)
      |> Map.new()

    all_rels =
      schemas
      |> Map.keys()
      |> Enum.map(fn name ->
        {name, storage_mod.stream(state, name) |> MapSet.new()}
      end)
      |> Map.new()

    caps = storage_mod.capabilities(state)

    provenance =
      if explain do
        rules_map = Map.new(ir.rules, fn r -> {r.id, r} end)

        %{
          fact_origins: finalize_origins(origins),
          rules: rules_map
        }
      else
        nil
      end

    %Knowledge{
      relations: all_rels,
      stats: %{
        iterations: total_iterations,
        duration_us: duration_us,
        relation_sizes: relation_sizes,
        capabilities: caps,
        termination: termination,
        completeness: if(termination == :fixpoint, do: :complete, else: :partial),
        completed_strata:
          if(termination == :fixpoint, do: length(ir.strata), else: failed_stratum),
        strategy: Keyword.get(opts, :strategy, :semi_naive),
        strategy_effective:
          Keyword.get(opts, :strategy_effective, Keyword.get(opts, :strategy, :semi_naive)),
        strategy_fallback: Keyword.get(opts, :strategy_fallback),
        goal: Keyword.get(opts, :goal),
        scope: scope_from_opts(opts)
      },
      provenance: provenance,
      schemas: schemas,
      internal_relations: Keyword.get(opts, :internal_relations, MapSet.new())
    }
  end

  defp maybe_unfreshen_wildcards(ir, true), do: ir

  defp maybe_unfreshen_wildcards(%IR{rules: rules} = ir, false) do
    %{ir | rules: Enum.map(rules, &unfreshen_rule/1)}
  end

  # The compiler lists the variables it generated in `:wildcard_vars`.
  defp unfreshen_rule(%IR.Rule{body: body} = rule) do
    case Map.get(rule.metadata, :wildcard_vars, []) do
      [] -> rule
      generated -> %{rule | body: Enum.map(body, &unfreshen_literal(&1, generated))}
    end
  end

  defp unfreshen_literal({:positive, %IR.Atom{terms: terms} = atom}, generated) do
    terms =
      Enum.map(terms, fn
        {:var, name} = term -> if name in generated, do: :wildcard, else: term
        term -> term
      end)

    {:positive, %{atom | terms: terms}}
  end

  defp unfreshen_literal(literal, _generated), do: literal

  defp scope_from_opts(opts) do
    case Keyword.get(opts, :goal) do
      {relation, _pattern} -> {:goal, relation}
      _ -> :global
    end
  end

  defp emit_result_telemetry(start_time, total_iterations, result, caps, stratum_count) do
    ExDatalog.Telemetry.emit_stop(
      start_time,
      total_iterations,
      result.stats.relation_sizes,
      stratum_count,
      caps.storage_type
    )
  end

  defp init_base_origins(facts) do
    facts
    |> Enum.reduce(%{}, fn %IR.Fact{relation: rel, values: vals}, acc ->
      tuple = vals |> Enum.map(&ir_value_to_native/1) |> List.to_tuple()
      Map.update(acc, rel, %{tuple => :base}, fn m -> Map.put(m, tuple, :base) end)
    end)
  end

  defp validate_stratification(%IR{} = ir) do
    relation_strata =
      ir.strata
      |> Enum.flat_map(fn %IR.Stratum{index: idx, relations: rels} ->
        Enum.map(rels, fn rel -> {rel, idx} end)
      end)
      |> Map.new()

    fact_relations = ir.facts |> Enum.map(& &1.relation) |> Enum.uniq()

    relation_strata =
      Enum.reduce(fact_relations, relation_strata, fn rel, acc ->
        Map.put_new(acc, rel, 0)
      end)

    unstratifiable =
      Enum.filter(ir.rules, fn rule ->
        Enum.any?(negative_literals(rule), fn {:negative, %IR.Atom{relation: rel}} ->
          Map.get(relation_strata, rel, 0) >= rule.stratum
        end)
      end)

    unstratifiable_aggregates =
      Enum.filter(ir.rules, fn rule ->
        has_aggregate?(rule) and
          Enum.any?(positive_literals(rule), fn {:positive, %IR.Atom{relation: rel}} ->
            rel != rule.head.relation and Map.get(relation_strata, rel, 0) >= rule.stratum
          end)
      end)

    cond do
      unstratifiable != [] ->
        {:error,
         "unstratifiable negation detected: #{format_unstratifiable_details(unstratifiable)}"}

      unstratifiable_aggregates != [] ->
        {:error,
         "unstratifiable aggregate detected: #{format_unstratifiable_aggregate_details(unstratifiable_aggregates)}"}

      true ->
        :ok
    end
  end

  defp positive_literals(%IR.Rule{body: body}) do
    Enum.filter(body, fn
      {:positive, _} -> true
      _ -> false
    end)
  end

  defp has_aggregate?(%IR.Rule{body: body}) do
    Enum.any?(body, fn
      {:constraint, %IR.Constraint{op: op}} -> ExDatalog.Constraint.aggregate_op?(op)
      _ -> false
    end)
  end

  defp format_unstratifiable_aggregate_details(rules) do
    Enum.map_join(rules, "; ", fn r ->
      "rule #{r.id} (head: #{r.head.relation}) aggregates over a relation in the same or higher stratum"
    end)
  end

  defp negative_literals(%IR.Rule{body: body}) do
    Enum.filter(body, fn
      {:negative, _} -> true
      _ -> false
    end)
  end

  defp format_unstratifiable_details(rules) do
    rules
    |> Enum.map_join("; ", fn r ->
      neg_deps =
        negative_literals(r) |> Enum.map(fn {:negative, %IR.Atom{relation: rel}} -> rel end)

      "rule #{r.id} (head: #{r.head.relation}) has unstratified negation on: #{Enum.join(neg_deps, ", ")}"
    end)
  end

  defp load_facts(state, facts, storage_mod) do
    grouped = Enum.group_by(facts, & &1.relation, & &1.values)

    Enum.reduce(grouped, state, fn {relation, values_list}, acc ->
      tuples =
        Enum.map(values_list, fn values ->
          values
          |> Enum.map(&ir_value_to_native/1)
          |> List.to_tuple()
        end)

      storage_mod.insert_many(acc, relation, tuples)
    end)
  end

  defp eval_strata(
         state,
         strata,
         rules,
         max_iterations,
         storage_mod,
         base_origins,
         ctx
       ) do
    Enum.reduce_while(strata, {state, 0, base_origins, :fixpoint, nil}, fn %IR.Stratum{
                                                                             index: stratum_idx
                                                                           },
                                                                           {s, total_iter,
                                                                            origins, term,
                                                                            _failed} ->
      stratum_rules = Enum.filter(rules, fn r -> r.stratum == stratum_idx end)

      if stratum_rules == [] do
        {:cont, {s, total_iter, origins, term, nil}}
      else
        Process.put(@progress_key, %{stratum: stratum_idx, iterations: total_iter, rule_id: nil})

        {new_state, iters, new_origins, stratum_term} =
          eval_stratum(s, stratum_rules, max_iterations, storage_mod, origins, ctx)

        continue_or_halt(
          stratum_term,
          new_state,
          total_iter + iters,
          new_origins,
          stratum_idx
        )
      end
    end)
  end

  defp continue_or_halt(:fixpoint, state, iters, origins, _stratum_idx) do
    {:cont, {state, iters, origins, :fixpoint, nil}}
  end

  defp continue_or_halt(term, state, iters, origins, stratum_idx) do
    {:halt, {state, iters, origins, term, stratum_idx}}
  end

  defp eval_stratum(
         state,
         rules,
         max_iterations,
         storage_mod,
         origins,
         constraint_ctx
       ) do
    all_rels = all_relation_names(rules)
    schemas = Keyword.get(constraint_ctx.opts, :schemas, %{})

    full = snapshot_facts(state, all_rels, storage_mod)
    delta = full
    old = empty_facts(all_rels)

    ctx = %{
      state: state,
      rules: rules,
      type_checks: Map.new(rules, &{&1.id, derived_type_checks(&1, schemas)}),
      full: full,
      delta: delta,
      old: old,
      all_rels: all_rels,
      iteration: 0,
      max_iterations: max_iterations,
      storage_mod: storage_mod,
      origins: origins,
      constraint_ctx: constraint_ctx,
      termination: :fixpoint
    }

    ctx = fixpoint(ctx)
    {ctx.state, ctx.iteration, ctx.origins, ctx.termination}
  end

  defp fixpoint(ctx) do
    case run_pass(ctx) do
      {:cont, next} ->
        update_progress(&%{&1 | iterations: &1.iterations + 1, rule_id: nil})
        fixpoint(next)

      {:halt, done} ->
        done
    end
  end

  defp update_progress(fun) do
    Process.put(@progress_key, fun.(Process.get(@progress_key)))
  end

  defp run_pass(ctx) do
    Deadline.check!()

    cond do
      delta_empty?(ctx.delta, ctx.all_rels) and not empty_delta_pass?(ctx) ->
        {:halt, ctx}

      ctx.iteration >= ctx.max_iterations ->
        extra_pass(ctx)

      true ->
        iterate_pass(ctx)
    end
  catch
    {:eval_timeout} -> {:halt, %{ctx | termination: :timeout}}
  end

  defp extra_pass(ctx) do
    track_origins = ctx.origins != nil

    {derived, derived_origins} = derive(ctx, track_origins)

    new_tuples = filter_new(derived, ctx.full)

    if all_mapsets_empty?(new_tuples) do
      origins =
        if track_origins do
          merge_origins(ctx.origins, derived_origins)
        else
          ctx.origins
        end

      {:halt, %{ctx | origins: origins}}
    else
      {:halt, %{ctx | termination: :iteration_limit}}
    end
  end

  defp empty_delta_pass?(ctx) do
    ctx.iteration == 0 and
      Enum.any?(ctx.rules, fn rule ->
        not Enum.any?(rule.body, &match?({:positive, _}, &1))
      end)
  end

  defp iterate_pass(ctx) do
    track_origins = ctx.origins != nil
    iterate_body(ctx, track_origins)
  end

  defp iterate_body(ctx, track_origins) do
    {derived_all, derived_origins} = derive(ctx, track_origins)

    new_tuples = filter_new(derived_all, ctx.full)

    origins =
      if track_origins do
        merge_origins(ctx.origins, derived_origins)
      else
        ctx.origins
      end

    if all_mapsets_empty?(new_tuples) do
      {:halt, %{ctx | origins: origins}}
    else
      # Last check before storage changes: a pass is kept whole or not at all.
      Deadline.check!()
      state = insert_new(ctx.state, new_tuples, ctx.storage_mod)
      old = ctx.full
      full = merge_new(ctx.full, new_tuples)
      delta = compute_delta(full, old, ctx.all_rels)

      {:cont,
       %{
         ctx
         | state: state,
           full: full,
           delta: delta,
           old: old,
           iteration: ctx.iteration + 1,
           origins: origins
       }}
    end
  end

  defp derive(ctx, track_origins) do
    %{full: full, delta: delta, old: old, constraint_ctx: constraint_ctx} = ctx

    {derived, origins} =
      Enum.reduce(ctx.rules, {%{}, %{}}, fn rule, {derived_acc, origins_acc} ->
        head_rel = rule.head.relation
        update_progress(&%{&1 | rule_id: rule.id})

        # With origins tracked, each rule is evaluated once: the derivation
        # pairs carry the head tuples too. Heads already in `full` are
        # dropped later by `filter_new/2`.
        {tuples, origins_acc} =
          if track_origins do
            pairs = Evaluator.eval_rule_derivations(rule, full, delta, old, constraint_ctx)
            {Enum.map(pairs, &elem(&1, 0)), track_pairs(origins_acc, head_rel, pairs, rule.id)}
          else
            {Evaluator.eval_rule_iteration(rule, full, delta, old, constraint_ctx), origins_acc}
          end

        Deadline.check!()
        check_derived_types(tuples, Map.fetch!(ctx.type_checks, rule.id), rule)

        new_derived =
          Map.update(
            derived_acc,
            head_rel,
            MapSet.new(tuples),
            &MapSet.union(&1, MapSet.new(tuples))
          )

        {new_derived, origins_acc}
      end)

    {derived, if(track_origins, do: origins, else: nil)}
  end

  defp check_derived_types(_tuples, [], _rule), do: :ok

  defp check_derived_types(tuples, checks, rule) do
    Enum.each(tuples, &check_tuple_types(&1, checks, rule))
  end

  defp check_tuple_types(tuple, checks, rule) do
    Enum.each(checks, fn {col, type} ->
      value = elem(tuple, col)

      unless ExDatalog.Value.matches_type?(value, type) do
        throw(
          {:evaluation_error,
           %ExDatalog.EvaluationError{
             reason: :type_mismatch,
             detail: %{
               relation: rule.head.relation,
               column: col,
               rule: rule.id,
               expected: type,
               actual: ExDatalog.Value.type_of(value)
             }
           }}
        )
      end
    end)
  end

  # Head columns that need a runtime type check. Worked out once per rule.
  defp derived_type_checks(rule, schemas) do
    derived_type_checks(rule, Map.get(schemas, rule.head.relation), schemas)
  end

  defp derived_type_checks(_rule, nil, _schemas), do: []

  defp derived_type_checks(rule, %{types: types}, schemas) do
    rule.head.terms
    |> Enum.zip(types)
    |> Enum.with_index()
    |> Enum.flat_map(fn {{term, type}, col} ->
      if type == :any or proven_safe_head_term?(term, type, rule, schemas) do
        []
      else
        [{col, type}]
      end
    end)
  end

  defp proven_safe_head_term?({:const, _}, _type, _rule, _schemas), do: true

  defp proven_safe_head_term?({:var, name}, type, rule, schemas) do
    Enum.any?(rule.body, &positive_atom_binds?(&1, name, type, schemas))
  end

  defp proven_safe_head_term?(_term, _type, _rule, _schemas), do: false

  defp positive_atom_binds?(
         {:positive, %IR.Atom{relation: rel, terms: terms}},
         name,
         type,
         schemas
       ) do
    case Map.get(schemas, rel) do
      %{types: col_types} ->
        terms
        |> Enum.zip(col_types)
        |> Enum.any?(fn
          {{:var, ^name}, ^type} -> true
          _ -> false
        end)

      _ ->
        false
    end
  end

  defp positive_atom_binds?(_literal, _name, _type, _schemas), do: false

  defp enrich_evaluation_error(%ExDatalog.EvaluationError{} = error, start_time) do
    info = Process.get(@progress_key, %{})
    elapsed_ms = div(System.monotonic_time(:microsecond) - start_time, 1000)

    %{
      error
      | stratum: error.stratum || Map.get(info, :stratum),
        iterations: error.iterations || Map.get(info, :iterations),
        rule_id: error.rule_id || Map.get(info, :rule_id),
        elapsed_ms: error.elapsed_ms || elapsed_ms
    }
  end

  # While evaluating, a derived fact's origin is `{seen_ids, derivations}`:
  # `seen_ids` is a MapSet of `{rule_id, body}` and `derivations` is in
  # reverse order. `finalize_origins/1` turns it into the public list.
  defp track_pairs(origins_acc, head_rel, pairs, rule_id) do
    Enum.reduce(pairs, origins_acc, fn pair, acc ->
      {tuple, body, aggregate} =
        case pair do
          {tuple, body, aggregate} -> {tuple, body, aggregate}
          {tuple, body} -> {tuple, body, nil}
        end

      derivation =
        %{id: {rule_id, body}, rule_id: rule_id, body: body}
        |> maybe_put_aggregate(aggregate)

      single = {MapSet.new([derivation.id]), [derivation]}

      Map.update(acc, head_rel, %{tuple => single}, fn rel_map ->
        Map.update(rel_map, tuple, single, &add_derivation(&1, derivation))
      end)
    end)
  end

  defp maybe_put_aggregate(derivation, nil), do: derivation
  defp maybe_put_aggregate(derivation, aggregate), do: Map.put(derivation, :aggregate, aggregate)

  defp add_derivation({seen, list} = origin, derivation) do
    if MapSet.member?(seen, derivation.id) do
      origin
    else
      {MapSet.put(seen, derivation.id), [derivation | list]}
    end
  end

  defp merge_origins(existing, new) do
    Map.merge(existing || %{}, new, fn _rel, left, right ->
      Map.merge(left, right, fn _tuple, left_origin, right_origin ->
        merge_origin(left_origin, right_origin)
      end)
    end)
  end

  defp merge_origin(:base, other), do: other
  defp merge_origin(other, :base), do: other

  defp merge_origin(left, {_seen, right_list}) do
    right_list |> Enum.reverse() |> Enum.reduce(left, &add_derivation(&2, &1))
  end

  defp finalize_origins(nil), do: nil

  defp finalize_origins(origins) do
    Map.new(origins, fn {rel, rel_map} ->
      {rel, Map.new(rel_map, fn {tuple, origin} -> {tuple, finalize_origin(origin)} end)}
    end)
  end

  defp finalize_origin(:base), do: :base
  defp finalize_origin({_seen, list}), do: Enum.reverse(list)

  defp filter_new(derived, full) do
    Map.new(derived, fn {rel, tuples} ->
      existing = Map.get(full, rel, MapSet.new())
      {rel, MapSet.difference(tuples, existing)}
    end)
  end

  defp insert_new(state, new_tuples, storage_mod) do
    Enum.reduce(new_tuples, state, fn {rel, tuples}, acc ->
      Enum.reduce(MapSet.to_list(tuples), acc, fn tuple, s_acc ->
        storage_mod.insert(s_acc, rel, tuple)
      end)
    end)
  end

  defp merge_new(full, new_tuples) do
    Enum.reduce(new_tuples, full, fn {rel, new_set}, acc ->
      Map.update(acc, rel, new_set, &MapSet.union(&1, new_set))
    end)
  end

  defp compute_delta(full, old, all_rels) do
    Enum.reduce(all_rels, %{}, fn rel, acc ->
      full_set = Map.get(full, rel, MapSet.new())
      old_set = Map.get(old, rel, MapSet.new())
      Map.put(acc, rel, MapSet.difference(full_set, old_set))
    end)
  end

  defp snapshot_facts(state, relations, storage_mod) do
    Enum.reduce(relations, %{}, fn rel, acc ->
      Map.put(acc, rel, storage_mod.stream(state, rel) |> MapSet.new())
    end)
  end

  defp empty_facts(relations) do
    Enum.reduce(relations, %{}, fn rel, acc ->
      Map.put(acc, rel, MapSet.new())
    end)
  end

  defp delta_empty?(delta, all_rels) do
    Enum.all?(all_rels, fn rel ->
      Map.get(delta, rel, MapSet.new()) |> MapSet.size() == 0
    end)
  end

  defp all_mapsets_empty?(map) do
    Enum.all?(map, fn {_rel, set} -> MapSet.size(set) == 0 end)
  end

  defp all_relation_names(rules) do
    rules
    |> Enum.flat_map(fn r -> [r.head.relation | body_relations(r)] end)
    |> Enum.uniq()
  end

  defp body_relations(rule) do
    rule.body
    |> Enum.flat_map(fn
      {:positive, %IR.Atom{relation: r}} -> [r]
      {:negative, %IR.Atom{relation: r}} -> [r]
      {:constraint, _} -> []
      {:callback, _} -> []
    end)
    |> Enum.uniq()
  end

  defp ir_value_to_native(value), do: ExDatalog.Value.from_ir(value)
end
