defmodule ExDatalog.AbductionSpike do
  @moduledoc """
  Time-boxed abduction prototype. Not a public API.

  The supported fragment is finite, positive, and function-free. Search
  enumerates subsets of the caller-supplied abducible universe, keeps
  subset-minimal sets, and verifies each set by ordinary materialization.
  """

  alias ExDatalog.{Knowledge, Program}

  @type hypothesis :: {String.t(), tuple()}

  def eligibility_program do
    Program.new()
    |> Program.add_relation("identity_verified", [:atom])
    |> Program.add_relation("residency_verified", [:atom])
    |> Program.add_relation("income_verified", [:atom])
    |> Program.add_relation("guarantor_verified", [:atom])
    |> Program.add_relation("eligible", [:atom])
    |> Program.add_fact("identity_verified", [:alice])
    |> Program.add_rule(
      {"eligible", [:P]},
      [
        {:positive, {"identity_verified", [:P]}},
        {:positive, {"residency_verified", [:P]}},
        {:positive, {"income_verified", [:P]}}
      ]
    )
    |> Program.add_rule(
      {"eligible", [:P]},
      [
        {:positive, {"identity_verified", [:P]}},
        {:positive, {"residency_verified", [:P]}},
        {:positive, {"guarantor_verified", [:P]}}
      ]
    )
  end

  def eligibility_abducibles do
    %{
      "residency_verified" => [{:alice}],
      "income_verified" => [{:alice}],
      "guarantor_verified" => [{:alice}]
    }
  end

  def abduce(program, {relation, tuple}, opts \\ []) do
    abducibles = Keyword.get(opts, :abducibles, %{})
    rejected = Keyword.get(opts, :rejected, [])
    confirmed = Keyword.get(opts, :confirmed, [])
    max_candidates = Keyword.get(opts, :max_candidates, 12)
    max_expansions = Keyword.get(opts, :max_expansions, 10_000)

    with :ok <- supported_fragment(program),
         :ok <- ground_goal(tuple),
         :ok <- no_conflict(confirmed, rejected),
         {:ok, universe} <- candidate_universe(program, abducibles, rejected, confirmed) do
      cond do
        length(universe) > max_candidates ->
          result(:incomplete, [], %{reason: :max_candidates, explored: 0})

        max_expansions == 0 ->
          result(:incomplete, [], %{reason: :zero_budget, explored: 0})

        true ->
          search(program, relation, tuple, universe, confirmed, max_expansions)
      end
    else
      {:error, reason} -> result(:error, [], %{reason: reason})
      {:unsupported, reason} -> result(:unsupported, [], %{reason: reason})
    end
  end

  def next_question(hypotheses) do
    hypotheses
    |> Enum.flat_map(&MapSet.to_list/1)
    |> Enum.frequencies()
    |> Enum.sort_by(fn {candidate, count} -> {-count, candidate} end)
    |> List.first()
    |> case do
      nil -> nil
      {candidate, _count} -> candidate
    end
  end

  defp search(program, relation, tuple, universe, confirmed, max_expansions) do
    base = add_facts(program, confirmed)

    case holds?(base, relation, tuple) do
      {:error, reason} ->
        result(:error, [], %{reason: reason})

      true ->
        result(:established, [MapSet.new()], %{explored: 1, complete: true})

      false ->
        finish_search(base, relation, tuple, universe, max_expansions)
    end
  end

  defp finish_search(base, relation, tuple, universe, max_expansions) do
    {found, explored, complete} =
      universe
      |> subsets()
      |> Enum.sort_by(&{MapSet.size(&1), Enum.sort(MapSet.to_list(&1))})
      |> Enum.reduce_while(
        {[], 0, true},
        &try_subset(&1, &2, base, relation, tuple, max_expansions)
      )

    summarize_search(found, explored, complete)
  end

  defp try_subset(_subset, {acc, explored, _complete}, _base, _relation, _tuple, max_expansions)
       when explored >= max_expansions do
    {:halt, {acc, explored, false}}
  end

  defp try_subset(subset, {acc, explored, _complete}, base, relation, tuple, _max_expansions) do
    overlay = add_facts(base, MapSet.to_list(subset))

    case holds?(overlay, relation, tuple) do
      true -> {:cont, {[subset | acc], explored + 1, true}}
      false -> {:cont, {acc, explored + 1, true}}
      {:error, reason} -> {:halt, {{:error, reason}, explored + 1, false}}
    end
  end

  defp summarize_search({:error, reason}, explored, _complete) do
    result(:error, [], %{reason: reason, explored: explored})
  end

  defp summarize_search(sets, explored, complete) do
    minimal = minimal_sets(sets)

    status =
      cond do
        not complete -> :incomplete
        minimal == [] -> :impossible
        true -> :possible
      end

    result(status, minimal, %{explored: explored, complete: complete})
  end

  defp supported_fragment(%Program{} = program) do
    unsupported =
      Enum.find(program.rules, fn rule ->
        Enum.any?(rule.body, fn
          {:negative, _} -> true
          {:callback, _} -> true
          _ -> false
        end) or Enum.any?(rule.constraints, &ExDatalog.Constraint.aggregate_op?(&1.op))
      end)

    if unsupported do
      {:unsupported, :unsupported_rule}
    else
      :ok
    end
  end

  defp ground_goal(tuple) when is_tuple(tuple) do
    if Tuple.to_list(tuple) |> Enum.all?(&ExDatalog.Value.supported_ground?/1) do
      :ok
    else
      {:error, :non_ground_goal}
    end
  end

  defp no_conflict(confirmed, rejected) do
    if MapSet.disjoint?(MapSet.new(confirmed), MapSet.new(rejected)) do
      :ok
    else
      {:error, :contradictory_evidence}
    end
  end

  defp candidate_universe(program, abducibles, rejected, confirmed) do
    derived = derived_relations(program)
    rejected = MapSet.new(rejected)
    confirmed = MapSet.new(confirmed)

    candidates =
      Enum.flat_map(abducibles, fn {relation, tuples} ->
        Enum.map(tuples, fn tuple -> {relation, tuple} end)
      end)
      |> Enum.uniq()

    cond do
      Enum.any?(candidates, fn {relation, _} -> relation in derived end) ->
        {:error, :derived_abducible}

      Enum.any?(candidates, fn {relation, tuple} ->
        schema = Program.relation(program, relation)
        is_nil(schema) or tuple_size(tuple) != schema.arity
      end) ->
        {:error, :candidate_outside_domain}

      Enum.any?(candidates, fn {relation, tuple} ->
        schema = Program.relation(program, relation)

        tuple
        |> Tuple.to_list()
        |> Enum.zip(schema.types)
        |> Enum.any?(fn {value, type} -> not ExDatalog.Value.matches_type?(value, type) end)
      end) ->
        {:error, :candidate_type_mismatch}

      true ->
        universe =
          candidates
          |> Enum.reject(&(&1 in rejected or &1 in confirmed or already_fact?(program, &1)))
          |> Enum.sort()

        {:ok, universe}
    end
  end

  defp derived_relations(program) do
    program.rules |> Enum.map(& &1.head.relation) |> MapSet.new()
  end

  defp already_fact?(program, {relation, tuple}) do
    Enum.any?(program.facts, fn {rel, values} ->
      rel == relation and List.to_tuple(values) == tuple
    end)
  end

  defp add_facts(program, facts) do
    Enum.reduce(facts, program, fn {relation, tuple}, acc ->
      Program.add_fact(acc, relation, Tuple.to_list(tuple))
    end)
  end

  defp holds?(program, relation, tuple) do
    case ExDatalog.materialize(program) do
      {:ok, knowledge} -> tuple in Knowledge.get(knowledge, relation)
      {:error, reason} -> {:error, reason}
    end
  end

  defp subsets(list) do
    Enum.reduce(list, [MapSet.new()], fn item, acc ->
      acc ++ Enum.map(acc, &MapSet.put(&1, item))
    end)
  end

  defp minimal_sets(sets) do
    sets
    |> Enum.uniq()
    |> Enum.reject(fn set ->
      Enum.any?(sets, fn other -> other != set and MapSet.subset?(other, set) end)
    end)
    |> Enum.sort_by(&{MapSet.size(&1), Enum.sort(MapSet.to_list(&1))})
  end

  defp result(status, hypotheses, stats) do
    %{status: status, hypotheses: hypotheses, stats: stats}
  end
end
