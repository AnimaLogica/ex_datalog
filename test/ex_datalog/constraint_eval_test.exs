defmodule ExDatalog.ConstraintEvalTest do
  use ExUnit.Case, async: true
  alias ExDatalog.Constraint.Context
  alias ExDatalog.Constraints.{Arithmetic, Comparison}
  alias ExDatalog.IR.Constraint, as: IRConstraint

  defp ctx, do: %Context{}

  defp cmp(op) do
    %IRConstraint{op: op, left: {:var, "X"}, right: {:var, "Y"}, result: nil}
  end

  test "string comparison uses lexicographic order" do
    assert {:ok, _} = Comparison.evaluate(cmp(:gt), %{"X" => "b", "Y" => "a"}, ctx())
    assert {:ok, _} = Comparison.evaluate(cmp(:lt), %{"X" => "a", "Y" => "b"}, ctx())
    assert {:ok, _} = Comparison.evaluate(cmp(:gte), %{"X" => "a", "Y" => "a"}, ctx())
  end

  test "Decimal comparison accepts mixed integer operands" do
    left = Decimal.new("2.0")
    right = Decimal.new("1.5")
    assert {:ok, _} = Comparison.evaluate(cmp(:gt), %{"X" => left, "Y" => right}, ctx())
    assert {:ok, _} = Comparison.evaluate(cmp(:gt), %{"X" => 3, "Y" => right}, ctx())
    assert {:ok, _} = Comparison.evaluate(cmp(:lt), %{"X" => left, "Y" => 3}, ctx())
  end

  test "incomparable comparison operands filter the binding" do
    assert :filter = Comparison.evaluate(cmp(:gt), %{"X" => :a, "Y" => 1}, ctx())
  end

  test "Decimal division produces a canonical quotient" do
    div_c = %IRConstraint{op: :div, left: {:var, "X"}, right: {:var, "Y"}, result: {:var, "Z"}}

    assert {:ok, %{"Z" => result}} =
             Arithmetic.evaluate(
               div_c,
               %{"X" => Decimal.new("1"), "Y" => Decimal.new("4")},
               ctx()
             )

    assert result == Decimal.new("0.25")
  end

  test "Decimal division by zero filters the binding" do
    div_c = %IRConstraint{op: :div, left: {:var, "X"}, right: {:var, "Y"}, result: {:var, "Z"}}

    assert :filter =
             Arithmetic.evaluate(
               div_c,
               %{"X" => Decimal.new("1"), "Y" => Decimal.new("0")},
               ctx()
             )
  end

  test "mixed integer and Decimal addition promotes the integer" do
    add_c = %IRConstraint{op: :add, left: {:var, "X"}, right: {:var, "Y"}, result: {:var, "Z"}}

    assert {:ok, %{"Z" => mixed}} =
             Arithmetic.evaluate(add_c, %{"X" => 1, "Y" => Decimal.new("2.5")}, ctx())

    assert mixed == Decimal.new("3.5")
  end

  test "non-numeric arithmetic operands filter the binding" do
    add_c = %IRConstraint{op: :add, left: {:var, "X"}, right: {:var, "Y"}, result: {:var, "Z"}}
    assert :filter = Arithmetic.evaluate(add_c, %{"X" => :a, "Y" => 1}, ctx())
  end

  test "an already-bound arithmetic result that disagrees filters the binding" do
    add_c = %IRConstraint{op: :add, left: {:var, "X"}, right: {:var, "Y"}, result: {:var, "Z"}}

    assert :filter =
             Arithmetic.evaluate(add_c, %{"X" => 1, "Y" => 2, "Z" => :nope}, ctx())
  end
end
