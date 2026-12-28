defmodule ExDatalog.MagicSets do
  @moduledoc """
  Magic-sets program transformation for demand-driven (goal-directed) evaluation.

  Magic sets rewrites a program so that bottom-up semi-naive evaluation computes
  only the facts relevant to a query goal, instead of the full least fixpoint.
  It is a **program transformation**: the engine is unchanged. Given a goal
  `{relation, pattern}`, the transformation:

  1. computes the goal's *adornment* (which argument positions are bound),
  2. generates `magic_<relation>_<adornment>` predicates capturing demand,
  3. rewrites recursive rules to consume the magic predicates,
  4. seeds the magic predicate with the bound goal constants.

  The transformed IR is then evaluated by the existing semi-naive engine.

  ## Scope (v0.5.0, experimental)

  - Positive recursive programs only.
  - A single goal.
  - Ground (constant) bound positions.

  Programs outside this scope fall back to full semi-naive evaluation
  (`{:fallback, reason}`), never producing incorrect results.
  """

  alias ExDatalog.IR

  @doc """
  Transforms an IR program for goal-directed evaluation.

  Returns `{:ok, transformed_ir}` when the magic-sets transformation applies,
  or `{:fallback, reason}` when the program is outside the supported scope (the
  caller should evaluate the original IR with semi-naive instead).
  """
  @spec transform(IR.t(), {String.t(), [term()]}) :: {:ok, IR.t()} | {:fallback, term()}
  def transform(%IR{} = ir, {goal_relation, goal_pattern}) do
    cond do
      not supported_program?(ir) ->
        {:fallback, :unsupported_program}

      not has_bound_position?(goal_pattern) ->
        {:fallback, :no_bound_positions}

      magic_name_collision?(ir) ->
        {:fallback, :magic_name_collision}

      mutually_recursive?(ir, goal_relation) ->
        {:fallback, :mutual_recursion}

      not demand_bound?(ir, goal_relation, goal_pattern) ->
        {:fallback, :unbound_demand}

      true ->
        do_transform(ir, goal_relation, goal_pattern)
    end
  end

  defp magic_name_collision?(%IR{relations: relations}) do
    Enum.any?(relations, fn %IR.Relation{name: name} -> String.starts_with?(name, "magic_") end)
  end

  # The rewrite only propagates demand for the goal relation. A goal that
  # depends on another relation in the same cycle can miss facts, so fall back.
  defp mutually_recursive?(%IR{rules: rules}, goal_relation) do
    graph = dependency_graph(rules)
    reachable = reachable_from(graph, goal_relation)

    goal_relation in reachable and
      Enum.any?(reachable, &(&1 != goal_relation and goal_relation in reachable_from(graph, &1)))
  end

  defp dependency_graph(rules) do
    Enum.reduce(rules, %{}, fn %IR.Rule{head: head, body: body}, acc ->
      deps =
        for {:positive, %IR.Atom{relation: rel}} <- body, do: rel

      Map.update(acc, head.relation, MapSet.new(deps), &MapSet.union(&1, MapSet.new(deps)))
    end)
  end

  defp reachable_from(graph, start), do: reachable_from(graph, [start], %{})

  defp reachable_from(_graph, [], seen), do: MapSet.new(Map.keys(seen))

  defp reachable_from(graph, [node | rest], seen) do
    if Map.has_key?(seen, node) do
      reachable_from(graph, rest, seen)
    else
      next = graph |> Map.get(node, MapSet.new()) |> MapSet.to_list()
      reachable_from(graph, next ++ rest, Map.put(seen, node, true))
    end
  end

  # Every bound goal position of a recursive body atom must be a constant or a
  # variable bound by the head, or by a positive atom before that recursive atom.
  defp demand_bound?(%IR{rules: rules}, goal_relation, goal_pattern) do
    bound_positions = bound_positions(goal_pattern)

    rules
    |> Enum.filter(&(&1.head.relation == goal_relation))
    |> Enum.all?(&rule_demand_bound?(&1, goal_relation, bound_positions))
  end

  defp rule_demand_bound?(%IR.Rule{head: head, body: body}, goal_relation, bound_positions) do
    head_bound = bound_vars(head, bound_positions)

    body
    |> Enum.with_index()
    |> Enum.all?(fn
      {{:positive, %IR.Atom{relation: ^goal_relation} = atom}, idx} ->
        prefix = Enum.take(body, idx)
        bound = MapSet.union(head_bound, vars_bound_by(prefix))
        positions_bound?(atom, bound_positions, bound)

      _other ->
        true
    end)
  end

  defp bound_vars(%IR.Atom{terms: terms}, bound_positions) do
    bound_positions
    |> Enum.flat_map(fn pos ->
      case Enum.at(terms, pos) do
        {:var, name} -> [name]
        _ -> []
      end
    end)
    |> MapSet.new()
  end

  defp vars_bound_by(prefix) do
    prefix
    |> Enum.flat_map(fn
      {:positive, %IR.Atom{terms: terms}} ->
        Enum.flat_map(terms, fn
          {:var, name} -> [name]
          _ -> []
        end)

      _ ->
        []
    end)
    |> MapSet.new()
  end

  defp positions_bound?(%IR.Atom{terms: terms}, bound_positions, bound) do
    Enum.all?(bound_positions, fn pos ->
      case Enum.at(terms, pos) do
        {:var, name} -> MapSet.member?(bound, name)
        {:const, _} -> true
        _ -> false
      end
    end)
  end

  # --- Scope checks ---

  defp supported_program?(%IR{rules: rules}) do
    Enum.all?(rules, fn rule ->
      not has_negation?(rule) and not has_aggregate?(rule)
    end)
  end

  defp has_negation?(%IR.Rule{body: body}) do
    Enum.any?(body, &match?({:negative, _}, &1))
  end

  defp has_aggregate?(%IR.Rule{body: body}) do
    Enum.any?(body, fn
      {:constraint, %IR.Constraint{op: op}} -> ExDatalog.Constraint.aggregate_op?(op)
      _ -> false
    end)
  end

  defp has_bound_position?(pattern) do
    Enum.any?(pattern, fn p -> p != :_ end)
  end

  # --- Transformation ---

  defp do_transform(%IR{} = ir, goal_relation, goal_pattern) do
    adornment = adornment(goal_pattern)
    magic_rel = magic_relation_name(goal_relation, adornment)
    bound_positions = bound_positions(goal_pattern)

    magic_relation = %IR.Relation{
      name: magic_rel,
      arity: bound_count(goal_pattern),
      types: bound_types(ir, goal_relation, goal_pattern)
    }

    seed_fact = seed_fact(magic_rel, goal_relation, goal_pattern)

    # Next available rule ID for supplementary rules
    max_rule_id = ir.rules |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end)
    next_id = max_rule_id + 1

    {rewritten_rules, supplementary_rules, _final_id} =
      ir.rules
      |> Enum.reduce({[], [], next_id}, fn rule, {rr, sr, id} ->
        {new_rr, new_srs, new_id} =
          rewrite_rule(rule, goal_relation, magic_rel, bound_positions, id)

        {[new_rr | rr], new_srs ++ sr, new_id}
      end)

    all_rules = Enum.reverse(rewritten_rules) ++ supplementary_rules

    :ok = assert_unique_rule_ids!(all_rules)

    new_relations = [magic_relation | ir.relations]
    new_facts = if seed_fact, do: [seed_fact | ir.facts], else: ir.facts

    # Recompute strata: the magic relation joins the goal relation's stratum.
    new_strata =
      inject_magic_into_strata(ir.strata, goal_relation, magic_rel, supplementary_rules)

    {:ok,
     %IR{
       ir
       | relations: new_relations,
         facts: new_facts,
         rules: all_rules,
         strata: new_strata
     }}
  end

  # Defensive invariant: the transformed IR must preserve unique rule IDs, the
  # same contract the compiler enforces. A violation here means the
  # supplementary-rule id assignment is broken.
  defp assert_unique_rule_ids!(rules) do
    ids = Enum.map(rules, & &1.id)
    duplicates = ids -- Enum.uniq(ids)

    if duplicates == [] do
      :ok
    else
      raise "MagicSets transform produced duplicate rule IDs: #{inspect(Enum.uniq(duplicates))}"
    end
  end

  defp adornment(pattern) do
    Enum.map_join(pattern, "", fn
      :_ -> "f"
      _ -> "b"
    end)
  end

  defp magic_relation_name(relation, adornment), do: "magic_#{relation}_#{adornment}"

  defp bound_count(pattern), do: Enum.count(pattern, fn p -> p != :_ end)

  defp bound_positions(pattern) do
    pattern
    |> Enum.with_index()
    |> Enum.filter(fn {p, _i} -> p != :_ end)
    |> Enum.map(fn {_p, i} -> i end)
  end

  defp bound_types(ir, goal_relation, pattern) do
    case Enum.find(ir.relations, fn r -> r.name == goal_relation end) do
      %IR.Relation{types: types} ->
        types
        |> Enum.zip(pattern)
        |> Enum.filter(fn {_t, p} -> p != :_ end)
        |> Enum.map(fn {t, _p} -> t end)

      nil ->
        List.duplicate(:any, bound_count(pattern))
    end
  end

  defp seed_fact(magic_rel, _goal_relation, pattern) do
    bound_values =
      pattern
      |> Enum.filter(fn p -> p != :_ end)
      |> Enum.map(&to_ir_value/1)

    case bound_values do
      [] -> nil
      values -> %IR.Fact{relation: magic_rel, values: values}
    end
  end

  defp to_ir_value(v), do: ExDatalog.Value.to_ir(v)

  # Rewrite a rule whose head is the goal relation: prepend the magic predicate
  # binding the bound head positions, so derivation is demand-restricted. Also
  # generate supplementary magic rules that propagate demand to recursive body
  # atoms referencing the goal relation.
  defp rewrite_rule(
         %IR.Rule{head: %IR.Atom{relation: rel} = head} = rule,
         goal_relation,
         magic_rel,
         bound_positions,
         next_id
       )
       when rel == goal_relation do
    magic_terms = bound_head_terms(head, bound_positions)
    magic_atom = %IR.Atom{relation: magic_rel, terms: magic_terms}
    rewritten = %IR.Rule{rule | body: [{:positive, magic_atom} | rule.body]}

    recursive_atoms =
      rule.body
      |> Enum.with_index()
      |> Enum.filter(fn
        {{:positive, %IR.Atom{relation: ^goal_relation}}, _idx} -> true
        _ -> false
      end)

    # Each supplementary rule gets a distinct id so the transformed IR keeps the
    # rule-id uniqueness invariant (a rule may contain several recursive body
    # atoms, e.g. `r(X,Z) :- r(X,Y), r(Y,Z)`).
    {supplementary, final_id} =
      Enum.map_reduce(recursive_atoms, next_id, fn {{:positive, body_atom}, idx}, id ->
        prefix_body = Enum.take(rule.body, idx)
        body_magic_terms = bound_head_terms(body_atom, bound_positions)

        sup_rule = %IR.Rule{
          id: id,
          head: %IR.Atom{relation: magic_rel, terms: body_magic_terms},
          body: [{:positive, magic_atom} | prefix_body],
          stratum: rule.stratum
        }

        {sup_rule, id + 1}
      end)

    {rewritten, supplementary, final_id}
  end

  defp rewrite_rule(rule, _goal_relation, _magic_rel, _bound_positions, next_id) do
    {rule, [], next_id}
  end

  defp bound_head_terms(%IR.Atom{terms: terms}, bound_positions) do
    bound_positions
    |> Enum.map(fn pos -> Enum.at(terms, pos) end)
  end

  defp inject_magic_into_strata(strata, goal_relation, magic_rel, supplementary_rules) do
    sup_rule_ids = Enum.map(supplementary_rules, & &1.id)

    Enum.map(strata, fn %IR.Stratum{relations: rels, rule_ids: rule_ids} = stratum ->
      if goal_relation in rels do
        %IR.Stratum{
          stratum
          | relations: [magic_rel | rels],
            rule_ids: rule_ids ++ sup_rule_ids
        }
      else
        stratum
      end
    end)
  end
end
