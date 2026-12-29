defmodule ExDatalog.ValueHelpersTest do
  use ExUnit.Case, async: true
  doctest ExDatalog.Value
  alias ExDatalog.Value

  test "Value.types includes Decimal" do
    assert :decimal in Value.types()
  end

  test "type_of classifies supported and unsupported values" do
    assert Value.type_of(1) == :integer
    assert Value.type_of(:a) == :atom
    assert Value.type_of(Decimal.new("1")) == :decimal
    assert Value.type_of(1.0) == :unsupported
  end

  test "matches_type? rejects a string for an integer column" do
    refute Value.matches_type?("1", :integer)
  end

  test "canonical normalizes Decimal elements inside lists" do
    assert Value.canonical([Decimal.new("1.0"), 2]) == [Decimal.new("1"), 2]
  end

  test "canonical_decimal rejects a non-decimal term" do
    assert {:error, :invalid_decimal} = Value.canonical_decimal(:nope)
  end

  test "decimal_from_string accepts scientific notation" do
    assert {:ok, canonical} = Value.decimal_from_string("1E+2")
    assert canonical == Decimal.new("100")
  end

  test "canonical raises on NaN" do
    assert_raise ArgumentError, fn -> Value.canonical(Decimal.new("NaN")) end
  end
end
