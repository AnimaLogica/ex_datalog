defmodule ExDatalog.M1TypesTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Program, Rule, Term}

  test "B10 rejects an unknown type name" do
    assert {:error, message} = Program.add_relation(Program.new(), "n", [:banana])
    assert message =~ "invalid type"
  end

  test "B10 rejects a string in an integer column" do
    program = Program.new() |> Program.add_relation("n", [:integer])
    assert {:error, message} = Program.add_fact(program, "n", ["1"])
    assert message =~ "expected :integer"
  end

  test "B9 rejects a list constant in a positive body atom with a clear error" do
    program =
      Program.new()
      |> Program.add_relation("item", [:any])
      |> Program.add_rule(
        Rule.new(
          Atom.new("item", [Term.var("X")]),
          [{:positive, Atom.new("item", [Term.const([:a, :b])])}]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :type_mismatch))
  end

  test "validator rejects a mismatched fact even if the builder is bypassed" do
    program = %Program{
      relations: %{"n" => %{arity: 1, types: [:integer]}},
      facts: [{"n", ["1"]}],
      rules: []
    }

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :type_mismatch))
  end
end
