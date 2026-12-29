defmodule ExDatalog.Validator.Safety do
  @moduledoc """
  Variable safety and range restriction checks for ExDatalog programs.

  A Datalog rule is **safe** when every variable in the rule head and in
  constraint inputs is bound by a positive body atom. Unsafe rules produce
  infinite or undefined results and must be rejected.

  ## Checks performed

  1. **Unsafe head variable** — a variable appears in the rule head but not
     in any positive body atom or arithmetic constraint result. Head variables
     may reference **any** arithmetic result regardless of constraint order,
     because all arithmetic constraints fire before head projection.

  2. **Unbound constraint variable** — a variable in a comparison constraint
     or in the input operands of an arithmetic constraint is not bound by any
     positive body atom or **earlier** arithmetic result. Constraints are
     validated in listed order; a result variable introduced by constraint `k`
     is only available to constraints `k+1` and later.

  3. **Wildcard in rule head** — wildcards (`:wildcard`) may not appear in
     rule heads because they do not bind a value.

  Wildcards in body atoms are allowed — they match any value without binding.

  ## Head vs. constraint asymmetry

  A variable introduced by an arithmetic constraint is always available to
  the rule head, regardless of where the constraint appears in the list. But
  the same variable is only available to **later** constraints. This means:

      # Safe: Z is bound by the constraint, head may reference it
      total(X, Z) :- value(X, A), Z = A + 1

      # Safe: head references Z even though Z comes from a later constraint
      combined(X, Z, W) :- value(X, A), W = Z + 1, Z = A + 2

      # Unsafe: W references Z at constraint position before Z is computed
      bad(X, W) :- value(X, A), W = Z + 1, Z = A + 2   # ERROR: Z unbound

  ## Examples

      # Safe: X and Y are bound by positive body atoms
      ancestor(X, Y) :- parent(X, Y)

      # Unsafe: Z is not bound in any positive body atom
      ancestor(X, Z) :- parent(X, Y)          # ERROR: Z is unsafe

      # Safe: arithmetic result variable Z is bound by the constraint
      total(X, Z) :- value(X, A), value(Y, A), Z = X + Y

  """

  alias ExDatalog.{Atom, Constraint, Rule}
  alias ExDatalog.Validator.Error

  @compile {:no_warn_undefined, ExDatalog.Validator.Error}

  @doc """
    Checks all rules in a program for variable safety violations.

  Returns a list of `ExDatalog.Validator.Error.t()` (empty if all rules are safe).

  Each error includes:
  - `kind` — `:unsafe_variable`, `:unbound_constraint_variable`, or `:wildcard_in_head`
  - `context` — `%{rule_index: i, variable: "X", ...}`
  - `message` — human-readable description
  """
  @spec check(ExDatalog.Program.t()) :: [Error.t()]
  def check(%ExDatalog.Program{rules: rules}) do
    rules
    |> Enum.with_index()
    |> Enum.flat_map(fn {rule, idx} -> check_rule(rule, idx) end)
  end

  @doc """
  Checks a single rule for variable safety violations.

  Returns a list of errors for that rule. Rules with invalid
  body literals (not `{:positive, _}` or `{:negative, _}`) are
  skipped — the structural validator catches those.
  """
  @spec check_rule(Rule.t(), non_neg_integer()) :: [Error.t()]
  def check_rule(%Rule{body: body} = rule, rule_index) do
    # Skip safety checks if any body literal is invalid — structural
    # validation will catch those.
    if Enum.all?(body, &valid_literal?/1) do
      # Variables bound by positive body atoms (the baseline for all checks).
      body_bound = positive_body_variables(rule)

      # For head safety: arithmetic results are also in scope regardless of
      # constraint order, because if the rule is evaluated at all, every
      # arithmetic constraint will have run.
      head_bound = all_bound_variables(rule)
      head_vars = Rule.head_variables(rule)

      []
      |> check_wildcards_in_head(rule, rule_index)
      |> check_unsafe_head_variables(head_vars, head_bound, rule_index)
      |> check_unbound_constraint_variables(rule, body_bound, rule_index)
      |> check_aggregates(rule, rule_index)
      |> check_callback_inputs(rule, body_bound, rule_index)
    else
      []
    end
  end

  # Callback input variables must be bound by positive body atoms. Callbacks
  # are filters (boolean) or value-binders; their inputs cannot be introduced
  # by the callback itself.
  defp check_callback_inputs(errors, %Rule{body: body}, body_bound, rule_index) do
    callbacks = for {:callback, cb} <- body, do: cb

    Enum.reduce(callbacks, errors, fn cb, acc ->
      unbound = Enum.reject(ExDatalog.Callback.input_variables(cb), fn v -> v in body_bound end)

      if unbound == [] do
        acc
      else
        [
          Error.new(
            :unbound_constraint_variable,
            %{rule_index: rule_index, variables: unbound, callback: {cb.module, cb.function}},
            "rule #{rule_index}: callback #{inspect(cb.module)}.#{cb.function} " <>
              "references unbound variable(s) #{Enum.join(unbound, ", ")}"
          )
          | acc
        ]
      end
    end)
  end

  defp valid_literal?({:positive, %Atom{}}), do: true
  defp valid_literal?({:negative, %Atom{}}), do: true
  defp valid_literal?({:callback, %ExDatalog.Callback{}}), do: true
  defp valid_literal?(_), do: false

  # --- Private helpers ---

  # Variables bound by positive body atoms only.
  # This is the starting bound set for sequential constraint validation.
  # Wildcards do not bind. Negative atoms do not bind (safety rule).
  defp positive_body_variables(%Rule{body: body}) do
    body
    |> Enum.flat_map(fn
      {:positive, atom} -> Atom.variables(atom)
      _ -> []
    end)
    |> Enum.uniq()
  end

  # Variables bound by positive body atoms plus ALL arithmetic constraint results.
  # Used for head-variable safety: if the rule body evaluates at all, every
  # arithmetic constraint will have computed its result, so arithmetic results
  # are in scope for the head regardless of constraint ordering.
  defp all_bound_variables(%Rule{constraints: constraints, body: body} = rule) do
    result_vars =
      Enum.flat_map(constraints, fn c ->
        if Constraint.arithmetic?(c) or Constraint.aggregate?(c),
          do: [Constraint.result_variable(c)],
          else: []
      end)

    callback_result_vars =
      for {:callback, cb} <- body,
          name = ExDatalog.Callback.result_variable(cb),
          name != nil,
          do: name

    (positive_body_variables(rule) ++ result_vars ++ callback_result_vars) |> Enum.uniq()
  end

  defp check_wildcards_in_head(errors, %Rule{head: head}, rule_index) do
    Enum.reduce(head.terms, errors, fn
      :wildcard, acc ->
        [
          Error.new(
            :wildcard_in_head,
            %{rule_index: rule_index, relation: head.relation},
            "rule #{rule_index}: wildcard in head of relation #{inspect(head.relation)}; " <>
              "head terms must be variables or constants"
          )
          | acc
        ]

      _, acc ->
        acc
    end)
  end

  defp check_unsafe_head_variables(errors, head_vars, bound, rule_index) do
    Enum.reduce(head_vars, errors, fn var, acc ->
      if var in bound do
        acc
      else
        [
          Error.new(
            :unsafe_variable,
            %{rule_index: rule_index, variable: var},
            "rule #{rule_index}: variable #{inspect(var)} in head is not bound " <>
              "by any positive body atom or arithmetic constraint"
          )
          | acc
        ]
      end
    end)
  end

  defp check_unbound_constraint_variables(
         errors,
         %Rule{constraints: constraints},
         body_bound,
         rule_index
       ) do
    # Process constraints in order, threading the bound set.
    # Each arithmetic constraint extends the bound set with its result variable
    # for subsequent constraints. Comparison constraints do not extend the bound set.
    {errors_out, _final_bound} =
      constraints
      |> Enum.with_index()
      |> Enum.reduce({errors, body_bound}, fn {c, c_idx}, {acc_errors, bound} ->
        {new_errors, new_bound} = check_constraint(c, c_idx, bound, rule_index, acc_errors)
        {new_errors, new_bound}
      end)

    errors_out
  end

  defp check_constraint(%Constraint{} = c, c_idx, bound, rule_index, acc) do
    input_vars = Constraint.input_variables(c)
    unbound = Enum.reject(input_vars, fn var -> var in bound end)

    new_errors =
      if unbound == [] do
        acc
      else
        [
          Error.new(
            :unbound_constraint_variable,
            %{rule_index: rule_index, constraint_index: c_idx, variables: unbound, op: c.op},
            "rule #{rule_index}, constraint #{c_idx}: #{Enum.join(unbound, ", ")} " <>
              "not bound before #{c.op} constraint"
          )
          | acc
        ]
      end

    # Arithmetic and aggregate constraints extend the bound set with their
    # result variable so that subsequent constraints may reference it.
    new_bound =
      if Constraint.arithmetic?(c) or Constraint.aggregate?(c) do
        case Constraint.result_variable(c) do
          nil -> bound
          var -> Enum.uniq([var | bound])
        end
      else
        bound
      end

    {new_errors, new_bound}
  end

  # Aggregate-specific safety:
  #   1. An aggregate may not appear in a self-recursive rule (aggregates are
  #      non-monotone and must be stratified above their inputs).
  #   2. The aggregate result variable must appear in the rule head, otherwise
  #      the computed value is silently discarded during projection.
  #   3. Aggregate outputs, dependencies, and group_by are checked separately.
  defp check_aggregates(errors, %Rule{} = rule, rule_index) do
    aggregates = Rule.aggregate_constraints(rule)

    errors
    |> check_aggregate_not_recursive(aggregates, rule, rule_index)
    |> check_aggregate_result_in_head(aggregates, rule, rule_index)
    |> check_aggregate_outputs(aggregates, rule, rule_index)
    |> check_aggregate_dependencies(aggregates, rule, rule_index)
    |> check_group_by(aggregates, rule, rule_index)
  end

  defp check_aggregate_outputs(errors, aggregates, %Rule{} = rule, rule_index) do
    body_vars = positive_body_variables(rule) ++ callback_result_variables(rule)
    result_vars = Enum.map(aggregates, &Constraint.result_variable/1)

    errors =
      Enum.reduce(aggregates, errors, fn agg, acc ->
        result = Constraint.result_variable(agg)

        if result in body_vars do
          [
            Error.new(
              :aggregate_output_bound,
              %{rule_index: rule_index, variable: result},
              "rule #{rule_index}: aggregate output #{result} is already bound"
            )
            | acc
          ]
        else
          acc
        end
      end)

    if length(result_vars) != length(Enum.uniq(result_vars)) do
      [
        Error.new(
          :aggregate_output_bound,
          %{rule_index: rule_index},
          "rule #{rule_index}: aggregate outputs must be distinct"
        )
        | errors
      ]
    else
      errors
    end
  end

  defp check_aggregate_dependencies(errors, [], _rule, _rule_index), do: errors

  defp check_aggregate_dependencies(errors, aggregates, %Rule{} = rule, rule_index) do
    result_vars = MapSet.new(Enum.map(aggregates, &Constraint.result_variable/1))

    errors =
      Enum.reduce(Rule.non_aggregate_constraints(rule), errors, fn constraint, acc ->
        used =
          [constraint.left, constraint.right, constraint.result]
          |> Enum.flat_map(fn
            {:var, name} -> [name]
            _ -> []
          end)

        if Enum.any?(used, &MapSet.member?(result_vars, &1)) do
          [
            Error.new(
              :aggregate_dependency,
              %{rule_index: rule_index, op: constraint.op},
              "rule #{rule_index}: constraint #{constraint.op} uses an aggregate output; " <>
                "filter or compute in a second rule"
            )
            | acc
          ]
        else
          acc
        end
      end)

    errors =
      Enum.reduce(rule.body, errors, fn
        {:negative, %ExDatalog.Atom{terms: terms}}, acc ->
          used = term_vars(terms)

          if Enum.any?(used, &MapSet.member?(result_vars, &1)) do
            [
              Error.new(
                :aggregate_dependency,
                %{rule_index: rule_index, polarity: :negative},
                "rule #{rule_index}: negation uses an aggregate output; " <>
                  "apply that filter in a second rule"
              )
              | acc
            ]
          else
            acc
          end

        {:callback, callback}, acc ->
          # A callback result that collides with an output is reported by
          # `check_aggregate_outputs/4`.
          used = ExDatalog.Callback.input_variables(callback)

          if Enum.any?(used, &MapSet.member?(result_vars, &1)) do
            [
              Error.new(
                :aggregate_dependency,
                %{rule_index: rule_index, callback: {callback.module, callback.function}},
                "rule #{rule_index}: callback uses an aggregate output; " <>
                  "apply that filter in a second rule"
              )
              | acc
            ]
          else
            acc
          end

        _, acc ->
          acc
      end)

    errors
  end

  defp callback_result_variables(%Rule{body: body}) do
    Enum.flat_map(body, fn
      {:callback, callback} -> List.wrap(ExDatalog.Callback.result_variable(callback))
      _ -> []
    end)
  end

  defp term_vars(terms) do
    Enum.flat_map(terms, fn
      {:var, name} -> [name]
      _ -> []
    end)
  end

  defp check_group_by(errors, [], %Rule{group_by: vars}, rule_index) when is_list(vars) do
    [
      Error.new(
        :invalid_group_by,
        %{rule_index: rule_index, group_by: vars},
        "rule #{rule_index}: group_by requires an aggregate"
      )
      | errors
    ]
  end

  defp check_group_by(errors, [], _rule, _rule_index), do: errors
  defp check_group_by(errors, _aggregates, %Rule{group_by: nil}, _rule_index), do: errors

  defp check_group_by(errors, aggregates, %Rule{} = rule, rule_index) do
    result_vars = Enum.map(aggregates, &Constraint.result_variable/1)

    expected =
      rule.head.terms
      |> Enum.flat_map(fn
        {:var, name} -> [name]
        _ -> []
      end)
      |> Enum.reject(&(&1 in result_vars))
      |> Enum.uniq()
      |> Enum.sort()

    if Enum.sort(rule.group_by) == expected do
      errors
    else
      [
        Error.new(
          :invalid_group_by,
          %{rule_index: rule_index, group_by: rule.group_by, expected: expected},
          "rule #{rule_index}: group_by must match the non-aggregate head variables"
        )
        | errors
      ]
    end
  end

  defp check_aggregate_result_in_head(errors, [], _rule, _rule_index), do: errors

  defp check_aggregate_result_in_head(errors, aggregates, %Rule{} = rule, rule_index) do
    head_vars = Rule.head_variables(rule)

    Enum.reduce(aggregates, errors, fn agg, acc ->
      result_var = Constraint.result_variable(agg)

      if result_var && result_var not in head_vars do
        [
          Error.new(
            :aggregate_result_not_in_head,
            %{rule_index: rule_index, variable: result_var, op: agg.op},
            "rule #{rule_index}: aggregate #{agg.op} result variable " <>
              "#{inspect(result_var)} does not appear in the rule head; " <>
              "the computed value would be silently discarded"
          )
          | acc
        ]
      else
        acc
      end
    end)
  end

  defp check_aggregate_not_recursive(errors, [], _rule, _rule_index), do: errors

  defp check_aggregate_not_recursive(errors, _aggregates, %Rule{} = rule, rule_index) do
    head_rel = rule.head.relation

    self_recursive? =
      Enum.any?(rule.body, fn
        {:positive, %Atom{relation: ^head_rel}} -> true
        {:negative, %Atom{relation: ^head_rel}} -> true
        _ -> false
      end)

    if self_recursive? do
      [
        Error.new(
          :aggregate_in_recursion,
          %{rule_index: rule_index, relation: head_rel},
          "rule #{rule_index}: aggregate over a self-recursive relation " <>
            "#{inspect(head_rel)} is not allowed; aggregates are non-monotone"
        )
        | errors
      ]
    else
      errors
    end
  end
end
