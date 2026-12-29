defmodule ExDatalog.AggregateSafetyTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Callback, Constraint, Program, Rule, Term}

  defmodule Preds do
    def ok?(_n), do: true
    def score(_e), do: 1
  end

  test "negation on an aggregate output is a validation error" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("badn", [:integer])
      |> Program.add_relation("ok", [:atom, :integer])
      |> Program.add_fact("emp", [:a, :eng])
      |> Program.add_rule(
        Rule.new(
          Atom.new("ok", [Term.var("D"), Term.var("N")]),
          [
            {:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])},
            {:negative, Atom.new("badn", [Term.var("N")])}
          ],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :aggregate_dependency))
  end

  test "a callback input that uses an aggregate output is a validation error" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("ok", [:atom, :integer])
      |> Program.add_fact("emp", [:a, :eng])
      |> Program.add_rule(
        Rule.new(
          Atom.new("ok", [Term.var("D"), Term.var("N")]),
          [
            {:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])},
            {:callback, Callback.new(Preds, :ok?, [Term.var("N")])}
          ],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :aggregate_dependency))
  end

  test "an aggregate cannot overwrite a callback result" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("ok", [:atom, :integer])
      |> Program.add_fact("emp", [:a, :eng])
      |> Program.add_rule(
        Rule.new(
          Atom.new("ok", [Term.var("D"), Term.var("N")]),
          [
            {:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])},
            {:callback, Callback.new(Preds, :score, [Term.var("E")], Term.var("N"))}
          ],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :aggregate_output_bound))
  end

  test "an aggregate cannot overwrite a positive body variable" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :integer])
      |> Program.add_relation("ok", [:atom, :integer])
      |> Program.add_fact("emp", [:eng, 1])
      |> Program.add_rule(
        Rule.new(
          Atom.new("ok", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("D"), Term.var("N")])}],
          [Constraint.count(Term.var("D"), Term.var("N"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :aggregate_output_bound))
  end

  test "an aggregate colliding with an arithmetic result is an aggregate dependency" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :integer])
      |> Program.add_relation("ok", [:atom, :integer])
      |> Program.add_fact("emp", [:eng, 1])
      |> Program.add_rule(
        Rule.new(
          Atom.new("ok", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("D"), Term.var("X")])}],
          [
            Constraint.add(Term.var("X"), Term.const(1), Term.var("N")),
            Constraint.count(Term.var("X"), Term.var("N"))
          ]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    kinds = Enum.map(errors, & &1.kind)
    assert :aggregate_dependency in kinds
    refute :aggregate_output_bound in kinds
  end

  test "group_by without an aggregate is a validation error" do
    program =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("dept", [:atom])
      |> Program.add_fact("emp", [:a, :eng])
      |> Program.add_rule(
        Rule.new(
          Atom.new("dept", [Term.var("D")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [],
          group_by: ["D"]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :invalid_group_by))
  end

  test "Rule.new/2 and Rule.new/3 keep working" do
    head = Atom.new("p", [Term.var("X")])
    body = [{:positive, Atom.new("q", [Term.var("X")])}]
    assert Rule.new(head, body).group_by == nil
    assert Rule.new(head, body, []).constraints == []
    assert Rule.new(head, body, [], group_by: ["X"]).group_by == ["X"]
  end

  test "group_by in a query is a compile error" do
    assert_raise ExDatalog.DSL.CompileError, ~r/group_by is not allowed/, fn ->
      Code.compile_string("""
      defmodule QueryGroupBy#{System.unique_integer([:positive])} do
        use ExDatalog.Schema

        relation :emp do
          field(:e, :atom)
          field(:d, :atom)
        end

        query :by_dept do
          find(D)
          where do
            emp(E, D)
            group_by(D)
          end
        end
      end
      """)
    end
  end
end
