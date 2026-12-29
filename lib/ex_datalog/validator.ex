defmodule ExDatalog.Validator do
  @moduledoc """
  Validation pipeline for ExDatalog programs.

  Validates a program in two stages:

  - **Phase 1 (structural)**: Checks relation references, arity consistency,
    and term validity. Runs on every `validate/1` call.

  - **Phase 2 (semantic)**: Checks variable safety, range restriction,
    wildcard-in-head, constraint binding, and stratified negation. Runs on
    every `validate/1` call after Phase 1 succeeds.

  All errors are collected (not short-circuited) so callers see the full
  picture. Returns `{:ok, program}` on success or `{:error, [errors]}` on
  failure.

  ## Examples

      iex> alias ExDatalog.{Program, Validator}
      iex> program = Program.new() |> Program.add_relation("edge", [:atom, :atom])
      iex> Validator.validate(program)
      {:ok, %ExDatalog.Program{}}

  """

  @compile {:no_warn_undefined, ExDatalog.Validator.Error}

  alias ExDatalog.{Atom, Program, Rule}
  alias ExDatalog.Validator.{Error, Safety, Stratification}

  @doc """
  Runs the full validation pipeline (structural + semantic) on a program.

  Returns `{:ok, program}` on success, or `{:error, [%Error{}]}` with all
  accumulated errors on failure.

  The returned program is the **same struct** that was passed in — list order
  of `facts` and `rules` is not modified. The builder API prepends for O(1)
  per-call cost, so `facts` and `rules` are in reverse insertion order (newest
  first). This is normalized internally during compilation.

  Calling `validate/1` is idempotent: `program == elem(validate(program), 1)`.
  """
  @spec validate(Program.t()) :: {:ok, Program.t()} | {:error, [Error.t()]}
  def validate(%Program{} = program) do
    # Normalize insertion order for validation checks: the builder prepends
    # facts and rules for O(1) per-call cost, so we reverse once to get
    # insertion order. We do NOT return the reversed struct — the original
    # program is returned unchanged so that validate/1 is referentially
    # transparent: program == elem(validate(program), 1).
    normalized = %{
      program
      | facts: Enum.reverse(program.facts),
        rules: Enum.reverse(program.rules)
    }

    errors =
      []
      |> check_relation_types(normalized)
      |> check_facts(normalized)
      |> check_rules(normalized)
      |> check_rule_types(normalized)
      |> check_safety(normalized)
      |> check_stratification(normalized)
      |> check_aggregate_stratification(normalized)

    case errors do
      [] -> {:ok, program}
      _ -> {:error, Enum.reverse(errors)}
    end
  end

  # --- Phase 1: Structural checks ---

  defp check_relation_types(errors, %Program{relations: rels}) do
    Enum.reduce(rels, errors, fn {name, %{types: types}}, acc ->
      Enum.reduce(types, acc, &maybe_invalid_type(&2, name, &1))
    end)
  end

  defp check_facts(errors, %Program{facts: facts, relations: rels}) do
    facts
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {{relation, values}, idx}, acc ->
      acc
      |> check_fact_undefined_relation(relation, rels, idx)
      |> check_fact_arity(relation, values, rels, idx)
      |> check_fact_types(relation, values, rels, idx)
    end)
  end

  defp check_fact_types(errors, relation, values, rels, idx) do
    case Map.fetch(rels, relation) do
      {:ok, %{types: types}} when length(values) == length(types) ->
        values
        |> Enum.zip(types)
        |> Enum.with_index()
        |> Enum.reduce(errors, &maybe_fact_type_error(&1, &2, relation, idx))

      _ ->
        errors
    end
  end

  defp check_fact_undefined_relation(errors, relation, rels, idx) do
    if Map.has_key?(rels, relation) do
      errors
    else
      [
        Error.new(
          :undefined_relation,
          %{relation: relation, fact_index: idx},
          "fact at index #{idx} references undefined relation #{inspect(relation)}"
        )
        | errors
      ]
    end
  end

  defp check_fact_arity(errors, relation, values, rels, idx) do
    case Map.fetch(rels, relation) do
      {:ok, %{arity: arity}} when length(values) != arity ->
        [
          Error.new(
            :arity_mismatch,
            %{relation: relation, expected: arity, got: length(values), fact_index: idx},
            "fact at index #{idx} for relation #{inspect(relation)}: " <>
              "expected #{arity} values, got #{length(values)}"
          )
          | errors
        ]

      _ ->
        errors
    end
  end

  defp check_rules(errors, %Program{rules: rules, relations: rels}) do
    rules
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {rule, idx}, acc ->
      acc
      |> check_rule_head(rule, rels, idx)
      |> check_rule_body(rule, rels, idx)
      |> check_rule_constraint_terms(rule, idx)
    end)
  end

  defp check_rule_head(errors, %Rule{head: head}, rels, idx) do
    check_atom(errors, head, rels, %{rule_index: idx, position: :head})
  end

  defp check_rule_body(errors, %Rule{body: body}, rels, idx) do
    body
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {literal, body_idx}, acc ->
      context = %{rule_index: idx, body_index: body_idx}

      case literal do
        {:positive, %Atom{} = atom} ->
          check_atom(acc, atom, rels, Map.put(context, :polarity, :positive))

        {:negative, %Atom{} = atom} ->
          check_atom(acc, atom, rels, Map.put(context, :polarity, :negative))

        {:callback, %ExDatalog.Callback{} = cb} ->
          check_callback(acc, cb, Map.put(context, :polarity, :callback))

        other ->
          [
            Error.new(
              :invalid_body_literal,
              Map.put(context, :literal, inspect(other)),
              "rule #{idx}, body position #{body_idx}: invalid literal #{inspect(other)}; " <>
                "must be {:positive, atom} or {:negative, atom}"
            )
            | acc
          ]
      end
    end)
  end

  defp check_callback(errors, %ExDatalog.Callback{} = callback, context) do
    errors
    |> check_callback_exported(callback, context)
    |> check_callback_arg_types(callback, context)
  end

  defp check_callback_arg_types(errors, %ExDatalog.Callback{arg_types: nil}, _context), do: errors

  defp check_callback_arg_types(errors, %ExDatalog.Callback{} = callback, context) do
    %{module: m, function: f, args: args, arg_types: types} = callback
    arity = length(args)

    if is_list(types) and length(types) == arity do
      errors
    else
      [
        Error.new(
          :invalid_callback,
          Map.merge(context, %{module: m, function: f, arity: arity, arg_types: types}),
          "#{location(context)} callback #{inspect(m)}.#{f}/#{arity} " <>
            "takes #{arity} argument(s), but its declared argument types are #{inspect(types)}"
        )
        | errors
      ]
    end
  end

  defp check_callback_exported(
         errors,
         %ExDatalog.Callback{module: m, function: f, args: args},
         context
       ) do
    arity = length(args)

    if Code.ensure_loaded?(m) and function_exported?(m, f, arity) do
      errors
    else
      [
        Error.new(
          :invalid_callback,
          Map.merge(context, %{module: m, function: f, arity: arity}),
          "#{location(context)} callback #{inspect(m)}.#{f}/#{arity} " <>
            "is not defined or not exported"
        )
        | errors
      ]
    end
  end

  defp check_atom(errors, %Atom{relation: rel, terms: terms}, rels, context) do
    case Map.fetch(rels, rel) do
      :error ->
        [
          Error.new(
            :undefined_relation,
            Map.put(context, :relation, rel),
            "#{location(context)} references undefined relation #{inspect(rel)}"
          )
          | errors
        ]

      {:ok, schema} ->
        errors
        |> check_atom_arity(rel, terms, schema, context)
        |> check_atom_terms(rel, terms, context)
    end
  end

  defp check_atom_arity(errors, relation, terms, schema, context) do
    %{arity: arity} = schema

    if length(terms) != arity do
      [
        Error.new(
          :arity_mismatch,
          Map.merge(context, %{relation: relation, expected: arity, got: length(terms)}),
          "#{location(context)} relation #{inspect(relation)}: " <>
            "expected #{arity} terms, got #{length(terms)}"
        )
        | errors
      ]
    else
      errors
    end
  end

  defp check_atom_terms(errors, relation, terms, context) do
    terms
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {term, term_idx}, acc ->
      if ExDatalog.Term.valid?(term) do
        acc
      else
        [
          Error.new(
            :invalid_term,
            Map.merge(context, %{relation: relation, term_index: term_idx, term: inspect(term)}),
            "#{location(context)} relation #{inspect(relation)}: " <>
              "invalid term at position #{term_idx}: #{inspect(term)}"
          )
          | acc
        ]
      end
    end)
  end

  defp check_rule_constraint_terms(errors, %Rule{constraints: constraints, body: body}, idx) do
    constraint_terms =
      Enum.flat_map(constraints, fn c -> [c.left, c.right, c.result] end)

    callback_terms =
      Enum.flat_map(body, fn
        {:callback, cb} -> cb.args ++ [cb.result]
        _ -> []
      end)

    (constraint_terms ++ callback_terms)
    |> Enum.reject(&is_nil/1)
    |> Enum.reduce(errors, fn term, acc ->
      if ExDatalog.Term.valid?(term) do
        acc
      else
        [
          Error.new(
            :invalid_term,
            %{rule_index: idx, term: inspect(term)},
            "rule #{idx}: invalid term #{inspect(term)}"
          )
          | acc
        ]
      end
    end)
  end

  defp check_rule_types(errors, %Program{rules: rules, relations: rels}) do
    rules
    |> Enum.with_index()
    |> Enum.reduce(errors, fn {rule, idx}, acc ->
      acc
      |> check_atom_types(rule.head, rels, %{rule_index: idx, position: :head})
      |> check_body_types(rule.body, rels, idx)
      |> check_variable_types(rule, rels, idx)
      |> check_comparison_types(rule, rels, idx)
      |> check_aggregate_input_types(rule, rels, idx)
    end)
  end

  defp check_body_types(errors, body, rels, idx) do
    body
    |> Enum.with_index()
    |> Enum.reduce(errors, fn
      {{:positive, atom}, body_idx}, acc ->
        check_atom_types(acc, atom, rels, %{rule_index: idx, position: {:body, body_idx}})

      {{:negative, atom}, body_idx}, acc ->
        check_atom_types(acc, atom, rels, %{rule_index: idx, position: {:body, body_idx}})

      {_other, _body_idx}, acc ->
        acc
    end)
  end

  defp check_atom_types(errors, %Atom{relation: rel, terms: terms}, rels, context) do
    case Map.fetch(rels, rel) do
      {:ok, %{types: types}} when length(terms) == length(types) ->
        terms
        |> Enum.zip(types)
        |> Enum.with_index()
        |> Enum.reduce(errors, fn {{term, type}, col}, acc ->
          check_term_type(acc, term, type, rel, col, context)
        end)

      _ ->
        errors
    end
  end

  defp check_term_type(errors, {:const, value}, type, rel, col, context) do
    if not is_list(value) and ExDatalog.Value.matches_type?(value, type) do
      errors
    else
      [
        Error.new(
          :type_mismatch,
          Map.merge(context, %{
            relation: rel,
            column: col,
            expected: type,
            actual: ExDatalog.Value.type_of(value)
          }),
          "#{location(context)} relation #{inspect(rel)} column #{col}: " <>
            "expected #{inspect(type)}, got #{inspect(ExDatalog.Value.type_of(value))}"
        )
        | errors
      ]
    end
  end

  defp check_term_type(errors, _term, _type, _rel, _col, _context), do: errors

  defp check_variable_types(errors, %Rule{} = rule, rels, idx) do
    inferred = inferred_var_types(rule, rels)

    inferred
    |> Enum.reduce(errors, fn {var, types}, acc ->
      concrete = types |> Enum.reject(&(&1 == :any)) |> Enum.uniq()

      if conflicting_types?(concrete) do
        [
          Error.new(
            :type_mismatch,
            %{rule_index: idx, variable: var, types: concrete},
            "rule #{idx} variable #{var} has conflicting types #{inspect(concrete)}"
          )
          | acc
        ]
      else
        acc
      end
    end)
  end

  defp inferred_var_types(%Rule{head: head, body: body, constraints: constraints}, rels) do
    occurrences =
      atom_var_types(head, rels) ++
        Enum.flat_map(body, fn
          {:positive, atom} -> atom_var_types(atom, rels)
          {:negative, atom} -> atom_var_types(atom, rels)
          _ -> []
        end)

    base = Enum.group_by(occurrences, &elem(&1, 0), &elem(&1, 1))

    Enum.reduce(constraints, base, fn constraint, acc ->
      add_constraint_result_type(acc, constraint)
    end)
  end

  defp add_constraint_result_type(types, %ExDatalog.Constraint{op: op, result: {:var, name}})
       when op in [:count, :count_distinct] do
    Map.update(types, name, [:integer], &[:integer | &1])
  end

  defp add_constraint_result_type(types, %ExDatalog.Constraint{op: :avg, result: {:var, name}}) do
    Map.update(types, name, [:decimal], &[:decimal | &1])
  end

  defp add_constraint_result_type(
         types,
         %ExDatalog.Constraint{op: op, left: left, result: {:var, name}}
       )
       when op in [:sum, :min, :max] do
    case term_type(left, types) do
      nil -> types
      type -> Map.update(types, name, [type], &[type | &1])
    end
  end

  defp add_constraint_result_type(
         types,
         %ExDatalog.Constraint{op: op, left: left, right: right, result: {:var, name}}
       )
       when op in [:add, :sub, :mul, :div] do
    case arithmetic_result_type(term_type(left, types), term_type(right, types)) do
      nil -> types
      type -> Map.update(types, name, [type], &[type | &1])
    end
  end

  defp add_constraint_result_type(types, _constraint), do: types

  defp term_type({:var, name}, types) do
    types
    |> Map.get(name, [])
    |> Enum.reject(&(&1 == :any))
    |> Enum.uniq()
    |> case do
      [type] -> type
      _ -> nil
    end
  end

  defp term_type({:const, value}, _types), do: ExDatalog.Value.type_of(value)
  defp term_type(_, _), do: nil

  defp arithmetic_result_type(:integer, :integer), do: :integer
  defp arithmetic_result_type(:decimal, :decimal), do: :decimal
  defp arithmetic_result_type(:integer, :decimal), do: :decimal
  defp arithmetic_result_type(:decimal, :integer), do: :decimal
  defp arithmetic_result_type(_, _), do: nil

  defp conflicting_types?(types), do: length(Enum.uniq(types)) > 1

  defp check_comparison_types(errors, %Rule{constraints: constraints} = rule, rels, idx) do
    types = inferred_var_types(rule, rels)

    Enum.reduce(constraints, errors, fn
      %ExDatalog.Constraint{op: op, left: left, right: right}, acc
      when op in [:eq, :neq, :lt, :lte, :gt, :gte] ->
        left_type = term_type(left, types)
        right_type = term_type(right, types)

        if comparable_types?(left_type, right_type) do
          acc
        else
          [
            Error.new(
              :type_mismatch,
              %{rule_index: idx, op: op, left: left_type, right: right_type},
              "rule #{idx}: #{op} compares #{inspect(left_type)} with #{inspect(right_type)}"
            )
            | acc
          ]
        end

      _, acc ->
        acc
    end)
  end

  defp comparable_types?(nil, _), do: true
  defp comparable_types?(_, nil), do: true
  defp comparable_types?(type, type), do: true
  defp comparable_types?(:integer, :decimal), do: true
  defp comparable_types?(:decimal, :integer), do: true
  defp comparable_types?(:any, _), do: true
  defp comparable_types?(_, :any), do: true
  defp comparable_types?(_, _), do: false

  defp check_aggregate_input_types(errors, %Rule{constraints: constraints} = rule, rels, idx) do
    types = inferred_var_types(rule, rels)

    Enum.reduce(constraints, errors, fn
      %ExDatalog.Constraint{op: op, left: left}, acc when op in [:sum, :avg, :min, :max] ->
        case term_type(left, types) do
          type when type in [nil, :any, :integer, :decimal] ->
            acc

          type ->
            [
              Error.new(
                :type_mismatch,
                %{rule_index: idx, op: op, input: type},
                "rule #{idx}: #{op} requires a numeric input, got #{inspect(type)}"
              )
              | acc
            ]
        end

      _, acc ->
        acc
    end)
  end

  defp atom_var_types(%Atom{relation: rel, terms: terms}, rels) do
    case Map.fetch(rels, rel) do
      {:ok, %{types: types}} when length(terms) == length(types) ->
        terms
        |> Enum.zip(types)
        |> Enum.flat_map(fn
          {{:var, name}, type} -> [{name, type}]
          _ -> []
        end)

      _ ->
        []
    end
  end

  # --- Phase 2: Semantic checks ---

  defp check_safety(errors, %Program{rules: []}) do
    errors
  end

  defp check_safety(errors, %Program{} = program) do
    Enum.reduce(Safety.check(program), errors, &[&1 | &2])
  end

  defp check_stratification(errors, %Program{rules: []}) do
    errors
  end

  defp check_stratification(errors, %Program{} = program) do
    case Stratification.check(program) do
      :ok -> errors
      {:error, strat_errors} -> Enum.reduce(strat_errors, errors, &[&1 | &2])
    end
  end

  defp check_aggregate_stratification(errors, %Program{rules: []}), do: errors

  defp check_aggregate_stratification(errors, %Program{} = program) do
    strata = Stratification.assign_strata(program)

    program.rules
    |> Enum.with_index()
    |> Enum.reduce(errors, &maybe_unstratified_aggregate(&1, &2, strata))
  end

  defp maybe_unstratified_aggregate({rule, idx}, acc, strata) do
    if Rule.has_aggregates?(rule) and unstratified_aggregate?(rule, strata) do
      [
        Error.new(
          :unstratified_aggregate,
          %{rule_index: idx, relation: rule.head.relation},
          "rule #{idx}: aggregate over a relation that is not in a strictly lower stratum"
        )
        | acc
      ]
    else
      acc
    end
  end

  defp unstratified_aggregate?(rule, strata) do
    head_stratum = Map.get(strata, rule.head.relation, 0)

    Enum.any?(rule.body, fn
      {:positive, %Atom{relation: rel}} ->
        rel != rule.head.relation and Map.get(strata, rel, 0) >= head_stratum

      _ ->
        false
    end)
  end

  # --- Helpers ---

  defp maybe_invalid_type(errors, name, type) do
    if ExDatalog.Value.valid_type?(type) do
      errors
    else
      invalid_type_error(errors, name, type)
    end
  end

  defp invalid_type_error(errors, name, type) do
    [
      Error.new(
        :invalid_type,
        %{relation: name, type: type},
        "relation #{inspect(name)} has invalid type #{inspect(type)}"
      )
      | errors
    ]
  end

  defp maybe_fact_type_error({{value, type}, col}, acc, relation, idx) do
    if typed_fact_value?(value, type) do
      acc
    else
      [
        Error.new(
          :type_mismatch,
          %{
            relation: relation,
            column: col,
            expected: type,
            actual: ExDatalog.Value.type_of(value),
            fact_index: idx
          },
          "fact at index #{idx} for relation #{inspect(relation)} column #{col}: " <>
            "expected #{inspect(type)}, got #{inspect(ExDatalog.Value.type_of(value))}"
        )
        | acc
      ]
    end
  end

  defp typed_fact_value?(value, type) do
    ExDatalog.Value.supported_ground?(value) and not is_list(value) and
      ExDatalog.Value.matches_type?(value, type)
  end

  defp location(%{rule_index: ri, position: :head}), do: "rule #{ri} head"

  defp location(%{rule_index: ri, body_index: bi, polarity: p}),
    do: "rule #{ri} body[#{bi}] (#{p})"

  defp location(%{rule_index: ri, body_index: bi}), do: "rule #{ri} body[#{bi}]"
  defp location(%{rule_index: ri}), do: "rule #{ri}"
end
