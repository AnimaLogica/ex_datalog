defmodule ExDatalog.Constraints.Arithmetic do
  @moduledoc """
  Arithmetic constraint implementation for the Constraint behaviour.

  Evaluates arithmetic constraints (`:add`, `:sub`, `:mul`, `:div`) which
  bind a result variable. Integer arithmetic stays as in v0.6. Mixed integer
  and Decimal arithmetic promotes the integer. Division by zero filters the
  binding. An already-bound result is an equality check.

  This module is the canonical evaluator for arithmetic operations. It is
  dispatched to by `ExDatalog.Constraint.evaluate/3` when the constraint's
  `op` is `:add`, `:sub`, `:mul`, or `:div`.
  """

  @behaviour ExDatalog.Constraint

  alias ExDatalog.Constraint.Context
  alias ExDatalog.DecimalContext
  alias ExDatalog.Engine.Binding
  alias ExDatalog.IR
  alias ExDatalog.Value

  @impl ExDatalog.Constraint
  @doc """
  Evaluates an arithmetic constraint against a binding environment.

  Accepts an `IR.Constraint` struct as produced by the compiler. Returns
  `{:ok, extended_binding}` when the arithmetic succeeds (result variable
  is bound), or `:filter` when division by zero occurs or an input variable
  is unbound.
  """
  @spec evaluate(IR.Constraint.t(), Binding.t(), Context.t()) ::
          {:ok, Binding.t()} | :filter
  def evaluate(
        %IR.Constraint{op: op, left: left, right: right, result: result},
        binding,
        _context
      ) do
    with {:ok, left_val} <- IR.resolve_operand(left, binding),
         {:ok, right_val} <- IR.resolve_operand(right, binding) do
      apply_arithmetic(op, left_val, right_val, result, binding)
    else
      :unbound -> :filter
    end
  end

  defp apply_arithmetic(:add, left, right, {:var, name}, binding)
       when is_integer(left) and is_integer(right),
       do: bind_or_check(binding, name, left + right)

  defp apply_arithmetic(:sub, left, right, {:var, name}, binding)
       when is_integer(left) and is_integer(right),
       do: bind_or_check(binding, name, left - right)

  defp apply_arithmetic(:mul, left, right, {:var, name}, binding)
       when is_integer(left) and is_integer(right),
       do: bind_or_check(binding, name, left * right)

  defp apply_arithmetic(:div, _left, 0, {:var, _name}, _binding), do: :filter

  defp apply_arithmetic(:div, left, right, {:var, name}, binding)
       when is_integer(left) and is_integer(right),
       do: bind_or_check(binding, name, div(left, right))

  defp apply_arithmetic(op, left, right, {:var, name}, binding) do
    if numeric?(left) and numeric?(right) do
      decimal_op(op, left, right, name, binding)
    else
      :filter
    end
  end

  defp apply_arithmetic(_op, _left, _right, _result, _binding), do: :filter

  defp decimal_op(op, left, right, name, binding) do
    result =
      DecimalContext.limited(fn ->
        decimal_result(op, to_decimal(left), to_decimal(right))
      end)

    case result do
      :division_by_zero -> :filter
      value -> bind_or_check(binding, name, value)
    end
  end

  defp decimal_result(:add, left, right), do: Value.exact_add(left, right)
  defp decimal_result(:sub, left, right), do: Value.exact_sub(left, right)
  defp decimal_result(:mul, left, right), do: Value.exact_mul(left, right)
  defp decimal_result(:div, _left, %Decimal{coef: 0}), do: :division_by_zero
  defp decimal_result(:div, left, right), do: Value.canonical(Decimal.div(left, right))

  defp numeric?(value), do: is_integer(value) or is_struct(value, Decimal)

  defp to_decimal(value) when is_integer(value), do: Value.decimal_from_integer(value)
  defp to_decimal(%Decimal{} = value), do: Value.canonical(value)

  # An already-bound result is an equality check. Overwriting it would derive
  # a tuple that the body never matched.
  defp bind_or_check(binding, name, value) do
    case Map.fetch(binding, name) do
      {:ok, existing} ->
        if Value.equal?(existing, value), do: {:ok, binding}, else: :filter

      :error ->
        {:ok, Map.put(binding, name, value)}
    end
  end
end
