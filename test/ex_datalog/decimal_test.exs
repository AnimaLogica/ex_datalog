defmodule ExDatalog.DecimalTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias ExDatalog.{Atom, Constraint, Knowledge, Program, Rule, Term, Value}

  test "canonical form equates 1.0 and 1.00 and signed zero" do
    assert Value.canonical(Decimal.new("1.0")) == Value.canonical(Decimal.new("1.00"))
    assert Value.canonical(Decimal.new("-0.00")) == Value.canonical(Decimal.new("0"))
    assert Value.canonical(Decimal.new("360.00")) == Decimal.new("360")
  end

  test "rejects NaN, infinity, and huge exponents" do
    assert {:error, :nan} = Value.canonical_decimal(Decimal.new("NaN"))
    assert {:error, :infinity} = Value.canonical_decimal(Decimal.new("Inf"))

    assert {:error, {:exponent_limit, 1_000_000_000}} =
             Value.canonical_decimal(%Decimal{sign: 1, coef: 1, exp: 1_000_000_000})

    assert {:error, _} = Value.parse_decimal("1E+1000000000")
  end

  test "0.1 + 0.2 equals 0.3" do
    program =
      Program.new()
      |> Program.add_relation("n", [:decimal])
      |> Program.add_relation("sum", [:decimal])
      |> Program.add_fact("n", [Decimal.new("0.1")])
      |> Program.add_rule(
        Rule.new(
          Atom.new("sum", [Term.var("Z")]),
          [{:positive, Atom.new("n", [Term.var("X")])}],
          [Constraint.add(Term.var("X"), Term.const(Decimal.new("0.2")), Term.var("Z"))]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)

    assert Value.canonical(Decimal.new("0.3")) in Enum.map(
             Knowledge.get(knowledge, "sum"),
             &elem(&1, 0)
           )
  end

  test "Decimal 1.00 and 1.0 deduplicate and join" do
    program =
      Program.new()
      |> Program.add_relation("a", [:decimal])
      |> Program.add_relation("b", [:decimal])
      |> Program.add_relation("joined", [:decimal])
      |> Program.add_fact("a", [Decimal.new("1.00")])
      |> Program.add_fact("a", [Decimal.new("1.0")])
      |> Program.add_fact("b", [Decimal.new("1")])
      |> Program.add_rule(
        Rule.new(
          Atom.new("joined", [Term.var("X")]),
          [
            {:positive, Atom.new("a", [Term.var("X")])},
            {:positive, Atom.new("b", [Term.var("X")])}
          ]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert MapSet.size(Knowledge.get(knowledge, "a")) == 1
    assert MapSet.size(Knowledge.get(knowledge, "joined")) == 1
  end

  test "integer 1 and Decimal 1 stay distinct" do
    program =
      Program.new()
      |> Program.add_relation("n", [:any])
      |> Program.add_fact("n", [1])
      |> Program.add_fact("n", [Decimal.new("1")])

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert MapSet.size(Knowledge.get(knowledge, "n")) == 2
  end

  test "arithmetic is independent of a hostile caller context" do
    previous = Decimal.Context.get()
    Decimal.Context.set(%Decimal.Context{precision: 1, rounding: :down})

    try do
      program =
        Program.new()
        |> Program.add_relation("pair", [:decimal, :decimal])
        |> Program.add_relation("sum", [:decimal])
        |> Program.add_fact("pair", [Decimal.new("1.25"), Decimal.new("2.50")])
        |> Program.add_rule(
          Rule.new(
            Atom.new("sum", [Term.var("Z")]),
            [{:positive, Atom.new("pair", [Term.var("X"), Term.var("Y")])}],
            [Constraint.add(Term.var("X"), Term.var("Y"), Term.var("Z"))]
          )
        )

      {:ok, knowledge} = ExDatalog.materialize(program)
      assert {Value.canonical(Decimal.new("3.75"))} in Knowledge.get(knowledge, "sum")
    after
      Decimal.Context.set(previous)
    end
  end

  test "DSL accepts negative integers and decimal literals" do
    defmodule DecimalDSL do
      use ExDatalog.Schema

      relation :n do
        field(:v, :decimal)
      end

      relation :i do
        field(:v, :integer)
      end

      fact(n(decimal("10.00")))
      fact(i(-5))
    end

    {:ok, knowledge} = DecimalDSL.materialize()
    assert {Value.canonical(Decimal.new("10"))} in Knowledge.get(knowledge, "n")
    assert {-5} in Knowledge.get(knowledge, "i")
  end

  property "canonicalization is idempotent" do
    check all(coef <- integer(0..100_000), exp <- integer(-6..0), sign <- member_of([1, -1])) do
      decimal = %Decimal{sign: sign, coef: coef, exp: exp}
      once = Value.canonical(decimal)
      assert Value.canonical(once) == once
    end
  end
end
