defmodule ExDatalog.Constraints.Comparison do
  @moduledoc """
  Comparison constraint implementation for the Constraint behaviour.

  Evaluates comparison constraints (`:gt`, `:lt`, `:gte`, `:lte`, `:eq`,
  `:neq`) which filter bindings without introducing new variable bindings.

  This module is the canonical evaluator for comparison operations. It is
  dispatched to by `ExDatalog.Constraint.evaluate/3` when the constraint's
  `op` is one of the comparison operators.
  """

  @behaviour ExDatalog.Constraint

  alias ExDatalog.Constraint.Context
  alias ExDatalog.Engine.Binding
  alias ExDatalog.IR

  @impl ExDatalog.Constraint
  @doc """
  Evaluates a comparison constraint against a binding environment.

  Accepts an `IR.Constraint` struct as produced by the compiler. Returns
  `{:ok, binding}` (unchanged) when the comparison succeeds, or `:filter`
  when it fails or an input variable is unbound.
  """
  @spec evaluate(IR.Constraint.t(), Binding.t(), Context.t()) ::
          {:ok, Binding.t()} | :filter
  def evaluate(%IR.Constraint{op: op, left: left, right: right}, binding, _context) do
    with {:ok, left_val} <- IR.resolve_operand(left, binding),
         {:ok, right_val} <- IR.resolve_operand(right, binding) do
      if apply_comparison(op, left_val, right_val) do
        {:ok, binding}
      else
        :filter
      end
    else
      :unbound -> :filter
    end
  end

  defp apply_comparison(:eq, left, right), do: ExDatalog.Value.equal?(left, right)
  defp apply_comparison(:neq, left, right), do: not ExDatalog.Value.equal?(left, right)

  defp apply_comparison(op, left, right) do
    case compare(left, right) do
      :gt -> op in [:gt, :gte]
      :lt -> op in [:lt, :lte]
      :eq -> op in [:gte, :lte]
      :incomparable -> false
    end
  end

  defp compare(left, right) when is_integer(left) and is_integer(right) do
    cond do
      left > right -> :gt
      left < right -> :lt
      true -> :eq
    end
  end

  defp compare(left, right) when is_binary(left) and is_binary(right) do
    cond do
      left > right -> :gt
      left < right -> :lt
      true -> :eq
    end
  end

  defp compare(%Decimal{} = left, %Decimal{} = right) do
    Decimal.compare(left, right)
  end

  # `Decimal.new/1` keeps every digit, so a comparison has no digit limit.
  defp compare(left, %Decimal{} = right) when is_integer(left) do
    Decimal.compare(Decimal.new(left), right)
  end

  defp compare(%Decimal{} = left, right) when is_integer(right) do
    Decimal.compare(left, Decimal.new(right))
  end

  defp compare(_, _), do: :incomparable
end
