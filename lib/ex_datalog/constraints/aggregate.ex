defmodule ExDatalog.Constraints.Aggregate do
  @moduledoc """
  Aggregate constraint evaluation: `count`, `sum`, `min`, `max`, `avg`,
  and `count_distinct`.

  Aggregates are not evaluated per binding. The engine groups the successful
  pre-aggregation bindings and reduces each group. Two rows that differ only
  in an anonymous column both count.

  `count` and `count_distinct` return integers. `sum` keeps the input numeric
  domain. `avg` of integers or Decimals returns a Decimal. Mixed numeric
  domains are rejected. An empty input produces no group.
  """

  alias ExDatalog.Engine.Deadline
  alias ExDatalog.Value

  @behaviour ExDatalog.Constraint

  @dialyzer {:nowarn_function, evaluate: 3}

  @impl ExDatalog.Constraint
  def evaluate(_constraint, _binding, _context) do
    raise "aggregate constraints are not evaluated per-binding; " <>
            "use ExDatalog.Engine.Evaluator group-and-reduce path"
  end

  @doc """
  Groups bindings by `group_vars` and reduces each group's `input_var`.

  ## Examples

      iex> bindings = [%{"D" => :eng, "E" => :a}, %{"D" => :eng, "E" => :b}, %{"D" => :ops, "E" => :c}]
      iex> ExDatalog.Constraints.Aggregate.group_and_reduce(bindings, ["D"], :count, "E", "N")
      ...> |> Enum.map(fn b -> {b["D"], b["N"]} end)
      ...> |> Enum.sort()
      [{:eng, 2}, {:ops, 1}]

  """
  @spec group_and_reduce([map()], [String.t()], atom(), String.t(), String.t()) :: [map()]
  def group_and_reduce(bindings, group_vars, op, input_var, result_var) do
    group_and_reduce_many(bindings, group_vars, [{op, input_var, result_var}])
  end

  @doc """
  Groups bindings and reduces several aggregates in one pass.

  `aggregates` is a list of `{op, input_var, result_var}` triples.
  """
  @spec group_and_reduce_many([map()], [String.t()], [{atom(), String.t(), String.t()}]) ::
          [map()]
  def group_and_reduce_many(bindings, group_vars, aggregates) do
    bindings
    |> Enum.with_index()
    |> Enum.group_by(fn {binding, idx} ->
      maybe_deadline(idx)
      Map.take(binding, group_vars)
    end)
    |> Enum.map(fn {_key, group} ->
      group = Enum.map(group, &elem(&1, 0))
      Enum.reduce(aggregates, hd(group), &put_aggregate(&1, &2, group))
    end)
  end

  defp put_aggregate({op, input_var, result_var}, acc, group) do
    values =
      group
      |> Enum.with_index()
      |> Enum.map(fn {binding, idx} ->
        maybe_deadline(idx)
        Map.fetch!(binding, input_var)
      end)

    Map.put(acc, result_var, compute(op, values))
  end

  defp maybe_deadline(idx) when rem(idx, 256) == 0, do: Deadline.check!()
  defp maybe_deadline(_idx), do: :ok

  defp compute(:count, values), do: length(values)

  defp compute(:count_distinct, values) do
    values
    |> Enum.map(&Value.canonical/1)
    |> MapSet.new()
    |> MapSet.size()
  end

  defp compute(:sum, values), do: reduce_sum(values)
  defp compute(:min, values), do: reduce_min(values)
  defp compute(:max, values), do: reduce_max(values)
  defp compute(:avg, values), do: reduce_avg(values)

  defp reduce_sum(values) do
    case numeric_domain(values) do
      :integer ->
        Enum.reduce(values, 0, &+/2)

      :decimal ->
        Enum.reduce(values, Value.decimal_from_integer(0), fn v, acc ->
          Value.exact_add(acc, to_decimal(v))
        end)
    end
  end

  defp reduce_min([]), do: raise(ArgumentError, "min aggregate called on empty group")

  defp reduce_min(values) do
    case numeric_domain(values) do
      :integer -> Enum.min(values)
      :decimal -> Enum.min_by(values, & &1, fn a, b -> Decimal.compare(a, b) != :gt end)
    end
  end

  defp reduce_max([]), do: raise(ArgumentError, "max aggregate called on empty group")

  defp reduce_max(values) do
    case numeric_domain(values) do
      :integer -> Enum.max(values)
      :decimal -> Enum.max_by(values, & &1, fn a, b -> Decimal.compare(a, b) != :lt end)
    end
  end

  defp reduce_avg(values) do
    domain = numeric_domain(values)
    count = length(values)

    sum =
      case domain do
        :integer -> Value.decimal_from_integer(Enum.sum(values))
        :decimal -> reduce_sum(values)
      end

    Value.canonical(Decimal.div(sum, Decimal.new(count)))
  end

  defp numeric_domain(values) do
    cond do
      Enum.all?(values, &is_integer/1) ->
        :integer

      Enum.all?(values, &match?(%Decimal{}, &1)) ->
        :decimal

      true ->
        throw(
          {:evaluation_error,
           %ExDatalog.EvaluationError{
             reason: :invalid_aggregate_input,
             detail: :invalid_aggregate_input
           }}
        )
    end
  end

  defp to_decimal(value) when is_integer(value), do: Value.decimal_from_integer(value)
  defp to_decimal(%Decimal{} = value), do: Value.canonical(value)
end
