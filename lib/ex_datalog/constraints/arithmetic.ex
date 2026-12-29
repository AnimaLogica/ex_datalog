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
  alias ExDatalog.Engine.Binding
  alias ExDatalog.IR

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
    with {:ok, left_d} <- to_decimal(left),
         {:ok, right_d} <- to_decimal(right) do
      decimal_op(op, left_d, right_d, name, binding)
    else
      :error -> :filter
    end
  end

  defp apply_arithmetic(_op, _left, _right, _result, _binding), do: :filter

  defp decimal_op(:div, _left, right, _name, _binding) when right.coef == 0, do: :filter

  defp decimal_op(op, left, right, name, binding) do
    result =
      case op do
        :add -> ExDatalog.Value.exact_add(left, right)
        :sub -> ExDatalog.Value.exact_sub(left, right)
        :mul -> ExDatalog.Value.exact_mul(left, right)
        :div -> Decimal.div(left, right)
      end

    bind_or_check(binding, name, ExDatalog.Value.canonical(result))
  rescue
    ArgumentError ->
      throw(
        {:evaluation_error,
         %ExDatalog.EvaluationError{reason: :arithmetic_limit, detail: :arithmetic_limit}}
      )
  end

  defp to_decimal(value) when is_integer(value),
    do: {:ok, ExDatalog.Value.decimal_from_integer(value)}

  defp to_decimal(%Decimal{} = value), do: {:ok, ExDatalog.Value.canonical(value)}
  defp to_decimal(_), do: :error

  # An already-bound result is an equality check. Overwriting it would derive
  # a tuple that the body never matched.
  defp bind_or_check(binding, name, value) do
    case Map.fetch(binding, name) do
      {:ok, existing} ->
        if ExDatalog.Value.equal?(existing, value), do: {:ok, binding}, else: :filter

      :error ->
        {:ok, Map.put(binding, name, value)}
    end
  end
end
