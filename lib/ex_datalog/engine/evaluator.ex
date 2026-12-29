defmodule ExDatalog.Engine.Evaluator do
  @moduledoc """
  Single-rule evaluation using k-position semi-naive delta computation.

  For a rule with k positive body atoms, each fixpoint iteration evaluates k
  variants. Variant i places the delta at body position i, uses full
  (existing + delta) for positions before i, and uses old (pre-iteration
  snapshot) for positions after i. This guarantees every derivation that
  involves at least one delta fact is counted exactly once, avoiding duplicates.

  ## Negation handling

  Negative body atoms (`{:negative, %IR.Atom{}}`) are **filters**, not
  participants in the k-position delta scheme. After all positive atoms are
  joined and constraints applied, each binding is checked against the negative
  atoms: a binding survives only if no tuple in the `full` relation matches
  the negative atom's terms under that binding. This ensures negation is
  evaluated against the fully-materialised lower-stratum relation, which is
  correct for stratified Datalog.

  ## Four views per relation

  The evaluator receives four logical "views" of each relation per iteration:

  - `full` — all facts currently known (existing + delta from previous iter).
  - `old` — snapshot of the relation at the start of the current iteration.
  - `delta` — facts newly derived in the previous iteration.

  For the initial iteration (i=0), `delta` is the EDB (base facts) and `old`
  is empty.

  ## Constraint handling

  After all body atoms are joined, constraints are applied sequentially.
  Comparisons filter bindings; arithmetic constraints extend bindings with
  their result variable. This matches the validator's sequential constraint
  ordering guarantee.
  """

  alias ExDatalog.Constraints.{Aggregate, BeamCallback}
  alias ExDatalog.Engine.{Binding, ConstraintEval, Deadline, Join}
  alias ExDatalog.IR

  @type binding :: Binding.t()
  @type relation_facts :: %{String.t() => MapSet.t(tuple())}

  @doc """
  Evaluates a single rule for one fixpoint iteration using k-position delta.

  Returns a list of head tuples derived by this rule in this iteration.
  Each tuple is an Elixir tuple of native values.

  Parameters:

  - `rule` — the IR rule to evaluate.
  - `full` — map from relation name to the full fact set.
  - `delta` — map from relation name to delta facts (newly derived).
  - `old` — map from relation name to old facts (pre-iteration snapshot).

  For variant i (0 ≤ i < k, where k is the number of positive body atoms):

  - Position i uses `delta(relation_i)`
  - Positions j < i use `full(relation_j)`
  - Positions j > i use `old(relation_j)`

  Negative atoms are applied as filters after the join, checking that no tuple
  in the `full` relation matches under the current binding.

  The results of all variants are unioned, then deduplicated against `full`
  for the head relation.
  """
  @spec eval_rule_iteration(
          IR.Rule.t(),
          relation_facts(),
          relation_facts(),
          relation_facts(),
          ExDatalog.Constraint.Context.t()
        ) ::
          [tuple()]
  def eval_rule_iteration(rule, full, delta, old, ctx \\ %ExDatalog.Constraint.Context{}) do
    head_relation = rule.head.relation
    existing = Map.get(full, head_relation, MapSet.new())

    if aggregate_rule?(rule) do
      rule
      |> eval_aggregate_rule(full, ctx)
      |> MapSet.new()
      |> MapSet.difference(existing)
      |> MapSet.to_list()
    else
      eval_normal_rule(rule, full, delta, old, ctx, existing)
    end
  end

  @doc """
  Returns each firing of `rule` in this iteration as `{head_tuple, body}`.

  `body` is the list of grounded positive atoms, `{relation, tuple}`, in
  source order. Head tuples already present in `full` are included, so a
  later firing of an existing fact is not discarded. Aggregate rules
  return an empty body.
  """
  @spec eval_rule_derivations(
          IR.Rule.t(),
          relation_facts(),
          relation_facts(),
          relation_facts(),
          ExDatalog.Constraint.Context.t()
        ) ::
          [{tuple(), [{String.t(), tuple()}]}]
  def eval_rule_derivations(rule, full, delta, old, ctx \\ %ExDatalog.Constraint.Context{}) do
    if aggregate_rule?(rule) do
      eval_aggregate_derivations(rule, full, ctx)
    else
      eval_normal_derivations(rule, full, delta, old, ctx)
    end
  end

  defp eval_normal_rule(rule, full, delta, old, ctx, existing) do
    positive_body = positive_atoms(rule)
    k = length(positive_body)

    if k == 0 do
      derived =
        [%{}]
        |> join_positive_body(rule.body, full)
        |> finish_bindings(rule, full, ctx)

      derived |> MapSet.new() |> MapSet.difference(existing) |> MapSet.to_list()
    else
      0..(k - 1)
      |> Enum.flat_map(&eval_variant_if_delta(rule, positive_body, full, delta, old, &1, ctx))
      |> MapSet.new()
      |> MapSet.difference(existing)
      |> MapSet.to_list()
    end
  end

  defp aggregate_rule?(%IR.Rule{body: body}) do
    Enum.any?(body, fn
      {:constraint, %ExDatalog.IR.Constraint{op: op}} -> ExDatalog.Constraint.aggregate_op?(op)
      _ -> false
    end)
  end

  # Aggregate rules are stratified above their source relations, so all source
  # facts are final in `full`. We join the positive body against `full`, apply
  # non-aggregate filters and negation, group by the head variables other than
  # the aggregate result, reduce each group, then project.
  defp eval_aggregate_rule(%IR.Rule{} = rule, full, ctx) do
    aggregates = find_aggregates(rule.body)

    joined = join_positive_body([%{}], rule.body, full)
    filtered = apply_constraints(rule.body, joined, ctx)
    with_callbacks = apply_callbacks(rule.body, filtered, ctx)
    bindings = apply_negation(rule.body, with_callbacks, full)

    result_vars =
      Enum.map(aggregates, fn %ExDatalog.IR.Constraint{result: {:var, name}} -> name end)

    group_vars =
      case Map.get(rule.metadata, :group_by) do
        vars when is_list(vars) and vars != [] -> vars
        _ -> aggregate_group_vars(rule.head, result_vars)
      end

    specs =
      Enum.map(aggregates, fn %ExDatalog.IR.Constraint{
                                op: op,
                                left: {:var, input_var},
                                result: {:var, result_var}
                              } ->
        {op, input_var, result_var}
      end)

    bindings
    |> Aggregate.group_and_reduce_many(group_vars, specs)
    |> Enum.map(&Join.project(rule.head, &1))
  end

  defp eval_aggregate_derivations(%IR.Rule{} = rule, full, ctx) do
    aggregates = find_aggregates(rule.body)

    joined = join_positive_body([%{}], rule.body, full)
    filtered = apply_constraints(rule.body, joined, ctx)
    with_callbacks = apply_callbacks(rule.body, filtered, ctx)
    bindings = apply_negation(rule.body, with_callbacks, full)

    result_vars =
      Enum.map(aggregates, fn %ExDatalog.IR.Constraint{result: {:var, name}} -> name end)

    group_vars =
      case Map.get(rule.metadata, :group_by) do
        vars when is_list(vars) and vars != [] -> vars
        _ -> aggregate_group_vars(rule.head, result_vars)
      end

    specs =
      Enum.map(aggregates, fn %ExDatalog.IR.Constraint{
                                op: op,
                                left: {:var, input_var},
                                result: {:var, result_var}
                              } ->
        {op, input_var, result_var}
      end)

    bindings
    |> Enum.group_by(fn binding -> Map.take(binding, group_vars) end)
    |> Enum.map(fn {group, group_bindings} ->
      reduced =
        group_bindings
        |> Aggregate.group_and_reduce_many(group_vars, specs)
        |> hd()

      tuple = Join.project(rule.head, reduced)

      evidence = %{
        ops: Enum.map(specs, &elem(&1, 0)),
        group: group,
        input_count: length(group_bindings),
        completeness: :complete,
        witnesses: :not_retained
      }

      {tuple, [], evidence}
    end)
  end

  defp find_aggregates(body) do
    Enum.flat_map(body, fn
      {:constraint, %ExDatalog.IR.Constraint{op: op} = c} ->
        if ExDatalog.Constraint.aggregate_op?(op), do: [c], else: []

      _ ->
        []
    end)
  end

  defp aggregate_group_vars(%IR.Atom{terms: terms}, result_vars) do
    terms
    |> Enum.flat_map(fn
      {:var, name} -> [name]
      _ -> []
    end)
    |> Enum.reject(&(&1 in result_vars))
    |> Enum.uniq()
  end

  @doc """
  Checks whether a binding satisfies a negative body atom.

  A negative atom `not R(t1, ..., tn)` is satisfied when no tuple in `full`
  for relation `R` matches the atom's terms under the given binding. If the
  atom's terms contain variables already bound, only tuples consistent with
  those bindings are considered. If the atom's terms contain only wildcards,
  any tuple in the relation causes the negative atom to fail.

  Returns `true` if the binding passes (no matching tuple), `false` otherwise.
  """
  @spec check_negative_atom(IR.Atom.t(), binding(), relation_facts()) :: boolean()
  def check_negative_atom(%IR.Atom{relation: relation, terms: terms}, binding, full) do
    tuples = Map.get(full, relation, MapSet.new())

    not Enum.any?(tuples, fn tuple ->
      case Join.match_tuple(terms, tuple, binding) do
        {:ok, _extended} -> true
        :no_match -> false
      end
    end)
  end

  defp positive_atoms(%IR.Rule{body: body}) do
    for {:positive, %IR.Atom{} = atom} <- body, do: atom
  end

  defp join_positive_body(initial_bindings, body, full) do
    positive_atoms = for {:positive, %IR.Atom{} = atom} <- body, do: atom

    Enum.reduce(positive_atoms, initial_bindings, fn atom, bindings ->
      tuples = MapSet.to_list(Map.get(full, atom.relation, MapSet.new()))
      Join.join(bindings, atom.terms, tuples)
    end)
  end

  defp finish_bindings(bindings, rule, full, ctx) do
    bindings = apply_constraints(rule.body, bindings, ctx)
    bindings = apply_callbacks(rule.body, bindings, ctx)
    bindings = apply_negation(rule.body, bindings, full)

    case bindings do
      [] -> []
      _ -> Enum.map(bindings, &Join.project(rule.head, &1))
    end
  end

  defp apply_callbacks(body, bindings, ctx) do
    callbacks = for {:callback, cb} <- body, do: cb

    case callbacks do
      [] ->
        bindings

      _ ->
        opts = callback_opts(ctx)

        Enum.flat_map(bindings, fn binding ->
          Deadline.check!()
          apply_callback_chain(callbacks, binding, opts)
        end)
    end
  end

  defp apply_callback_chain(callbacks, binding, opts) do
    Enum.reduce_while(callbacks, [binding], fn cb, [b] ->
      step_callback(BeamCallback.apply_callback(cb, b, opts))
    end)
  end

  defp step_callback({:ok, new_b}), do: {:cont, [new_b]}
  defp step_callback(:filter), do: {:halt, []}
  defp step_callback({:error, error}), do: throw({:evaluation_error, error})

  defp callback_opts(%ExDatalog.Constraint.Context{opts: opts}) when is_list(opts), do: opts
  defp callback_opts(_), do: []

  defp eval_variant(rule, positive_body, full, delta, old, delta_pos, ctx) do
    bindings =
      positive_body
      |> Enum.with_index()
      |> Enum.reduce([%{}], fn {atom, idx}, acc ->
        relation = atom.relation

        tuples =
          cond do
            idx == delta_pos ->
              MapSet.to_list(Map.get(delta, relation, MapSet.new()))

            idx < delta_pos ->
              MapSet.to_list(Map.get(full, relation, MapSet.new()))

            true ->
              MapSet.to_list(Map.get(old, relation, MapSet.new()))
          end

        Join.join(acc, atom.terms, tuples)
      end)

    finish_bindings(bindings, rule, full, ctx)
  end

  defp eval_normal_derivations(rule, full, delta, old, ctx) do
    positive_body = positive_atoms(rule)
    k = length(positive_body)

    bindings =
      if k == 0 do
        [%{}]
        |> join_positive_body(rule.body, full)
        |> collected_bindings(rule, full, ctx)
      else
        0..(k - 1)
        |> Enum.flat_map(&variant_bindings(rule, positive_body, full, delta, old, &1, ctx))
      end

    bindings
    |> Enum.map(&derivation_pair(rule, &1))
    |> Enum.uniq()
  end

  defp variant_bindings(rule, positive_body, full, delta, old, delta_pos, ctx) do
    delta_relation = Enum.at(positive_body, delta_pos).relation

    if MapSet.size(Map.get(delta, delta_relation, MapSet.new())) == 0 do
      []
    else
      bindings =
        positive_body
        |> Enum.with_index()
        |> Enum.reduce([%{}], fn {atom, idx}, acc ->
          tuples = variant_tuples(atom.relation, idx, delta_pos, full, delta, old)
          Join.join(acc, atom.terms, tuples)
        end)

      collected_bindings(bindings, rule, full, ctx)
    end
  end

  defp variant_tuples(relation, idx, delta_pos, full, delta, old) do
    source =
      cond do
        idx == delta_pos -> delta
        idx < delta_pos -> full
        true -> old
      end

    MapSet.to_list(Map.get(source, relation, MapSet.new()))
  end

  defp collected_bindings(bindings, rule, full, ctx) do
    bindings = apply_constraints(rule.body, bindings, ctx)
    bindings = apply_callbacks(rule.body, bindings, ctx)
    apply_negation(rule.body, bindings, full)
  end

  defp derivation_pair(rule, binding) do
    head = Join.project(rule.head, binding)

    body =
      for {:positive, %IR.Atom{} = atom} <- rule.body do
        {atom.relation, Join.project(atom, binding)}
      end

    {head, body}
  end

  defp eval_variant_if_delta(rule, positive_body, full, delta, old, delta_pos, ctx) do
    delta_relation = Enum.at(positive_body, delta_pos).relation

    if MapSet.size(Map.get(delta, delta_relation, MapSet.new())) == 0 do
      []
    else
      eval_variant(rule, positive_body, full, delta, old, delta_pos, ctx)
    end
  end

  defp apply_constraints(body, bindings, ctx) do
    # Aggregate constraints are NOT evaluated per binding; they are handled by
    # the group-and-reduce aggregate path. Exclude them here so the normal
    # per-binding pipeline never feeds them to ConstraintEval.
    constraints =
      for {:constraint, %ExDatalog.IR.Constraint{op: op} = c} <- body,
          not ExDatalog.Constraint.aggregate_op?(op),
          do: c

    Enum.flat_map(bindings, fn b ->
      Deadline.check!()

      case ConstraintEval.apply(constraints, b, ctx) do
        {:ok, new_b} -> [new_b]
        :filter -> []
      end
    end)
  end

  defp apply_negation(body, bindings, full) do
    negative_atoms = for {:negative, atom} <- body, do: atom

    Enum.filter(bindings, fn binding ->
      Deadline.check!()

      Enum.all?(negative_atoms, fn atom ->
        check_negative_atom(atom, binding, full)
      end)
    end)
  end
end
