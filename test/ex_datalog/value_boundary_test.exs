defmodule ExDatalog.ValueBoundaryTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Callback, Constraint, Knowledge, Program, Rule, Term}

  @backends [ExDatalog.Storage.Map, ExDatalog.Storage.ETS]

  defmodule Preds do
    def as_string(_x), do: "not an int"
    def as_float(_x), do: 1.5
    def as_tuple(_x), do: {:a, self()}
    def as_nan(_x), do: Decimal.new("NaN")
    def decimal_100(_x), do: Decimal.new("1.00")
    def decimal_1(_x), do: Decimal.new("1")
    def decimal_neg_zero(_x), do: Decimal.new("-0")
    def echo(x), do: x
  end

  defp callback_program(fun, result_types) do
    Program.new()
    |> Program.add_relation("src", [:integer])
    |> Program.add_relation("out", result_types)
    |> Program.add_fact("src", [1])
    |> Program.add_rule(
      Rule.new(
        Atom.new("out", [Term.var("Y")]),
        [
          {:positive, Atom.new("src", [Term.var("X")])},
          {:callback, Callback.new(Preds, fun, [Term.var("X")], Term.var("Y"))}
        ]
      )
    )
  end

  for backend <- @backends do
    for explain <- [false, true] do
      test "unsupported callback results are callback_result on #{inspect(backend)} explain=#{explain}" do
        opts = [storage: unquote(backend), explain: unquote(explain)]

        for fun <- [:as_float, :as_tuple, :as_nan] do
          assert {:error, %ExDatalog.EvaluationError{reason: :callback_result}} =
                   ExDatalog.materialize(callback_program(fun, [:integer]), opts)
        end
      end

      test "wrong-type callback strings are type_mismatch on #{inspect(backend)} explain=#{explain}" do
        assert {:error,
                %ExDatalog.EvaluationError{
                  reason: :type_mismatch,
                  detail: %{relation: "out", expected: :integer, actual: :string}
                }} =
                 ExDatalog.materialize(callback_program(:as_string, [:integer]),
                   storage: unquote(backend),
                   explain: unquote(explain)
                 )
      end
    end
  end

  test "callback_error: :filter does not hide a derived type mismatch" do
    assert {:error, %ExDatalog.EvaluationError{reason: :type_mismatch}} =
             ExDatalog.materialize(callback_program(:as_string, [:integer]),
               callback_error: :filter
             )
  end

  for backend <- @backends do
    test "decimal arithmetic into an integer column is a type mismatch on #{inspect(backend)}" do
      program =
        Program.new()
        |> Program.add_relation("n", [:any])
        |> Program.add_relation("out", [:integer])
        |> Program.add_fact("n", [Decimal.new("1.5")])
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("Z")]),
            [{:positive, Atom.new("n", [Term.var("X")])}],
            [Constraint.add(Term.var("X"), Term.const(Decimal.new("1")), Term.var("Z"))]
          )
        )

      assert {:error, %ExDatalog.EvaluationError{reason: :type_mismatch}} =
               ExDatalog.materialize(program, storage: unquote(backend))
    end

    test "avg into an integer column is rejected on #{inspect(backend)}" do
      program =
        Program.new()
        |> Program.add_relation("n", [:atom, :integer])
        |> Program.add_relation("out", [:atom, :integer])
        |> Program.add_fact("n", [:a, 1])
        |> Program.add_fact("n", [:a, 2])
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("K"), Term.var("A")]),
            [{:positive, Atom.new("n", [Term.var("K"), Term.var("X")])}],
            [Constraint.avg(Term.var("X"), Term.var("A"))]
          )
        )

      assert {:error, errors} = ExDatalog.materialize(program, storage: unquote(backend))
      assert Enum.any?(errors, &(&1.kind == :type_mismatch))
    end

    test "a string from an any column cannot enter an integer column on #{inspect(backend)}" do
      program =
        Program.new()
        |> Program.add_relation("src", [:any])
        |> Program.add_relation("out", [:integer])
        |> Program.add_fact("src", ["nope"])
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("X")]),
            [{:positive, Atom.new("src", [Term.var("X")])}]
          )
        )

      assert {:error, %ExDatalog.EvaluationError{reason: :type_mismatch}} =
               ExDatalog.materialize(program, storage: unquote(backend))
    end
  end

  test "sum over a string column is a validation error" do
    program =
      Program.new()
      |> Program.add_relation("src", [:atom, :string])
      |> Program.add_relation("out", [:atom, :string])
      |> Program.add_fact("src", [:a, "1"])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("K"), Term.var("S")]),
          [{:positive, Atom.new("src", [Term.var("K"), Term.var("X")])}],
          [Constraint.sum(Term.var("X"), Term.var("S"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :type_mismatch))
  end

  test "count into a string column is a validation error" do
    program =
      Program.new()
      |> Program.add_relation("src", [:atom])
      |> Program.add_relation("out", [:string])
      |> Program.add_fact("src", [:a])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("N")]),
          [{:positive, Atom.new("src", [Term.var("X")])}],
          [Constraint.count(Term.var("X"), Term.var("N"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :type_mismatch))
  end

  test "comparing an integer variable with a string constant is a validation error" do
    program =
      Program.new()
      |> Program.add_relation("src", [:integer])
      |> Program.add_relation("out", [:integer])
      |> Program.add_fact("src", [1])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("X")]),
          [{:positive, Atom.new("src", [Term.var("X")])}],
          [Constraint.gt(Term.var("X"), Term.const("a"))]
        )
      )

    assert {:error, errors} = ExDatalog.validate(program)
    assert Enum.any?(errors, &(&1.kind == :type_mismatch))
  end

  test "integer and Decimal comparisons stay valid" do
    program =
      Program.new()
      |> Program.add_relation("src", [:integer])
      |> Program.add_relation("out", [:integer])
      |> Program.add_fact("src", [3])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("X")]),
          [{:positive, Atom.new("src", [Term.var("X")])}],
          [Constraint.gt(Term.var("X"), Term.const(Decimal.new("1")))]
        )
      )

    assert {:ok, knowledge} = ExDatalog.materialize(program)
    assert Knowledge.get(knowledge, "out") == MapSet.new([{3}])
  end

  for backend <- @backends do
    test "callback Decimals are canonicalized on #{inspect(backend)}" do
      program =
        Program.new()
        |> Program.add_relation("src", [:atom])
        |> Program.add_relation("out", [:decimal])
        |> Program.add_fact("src", [:a])
        |> Program.add_fact("src", [:b])
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("Y")]),
            [
              {:positive, Atom.new("src", [Term.var("X")])},
              {:callback, Callback.new(Preds, :decimal_100, [Term.var("X")], Term.var("Y"))}
            ]
          )
        )
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("Y")]),
            [
              {:positive, Atom.new("src", [Term.var("X")])},
              {:callback, Callback.new(Preds, :decimal_1, [Term.var("X")], Term.var("Y"))}
            ]
          )
        )

      {:ok, knowledge} = ExDatalog.materialize(program, storage: unquote(backend))
      values = knowledge |> Knowledge.get("out") |> MapSet.to_list()
      assert length(values) == 1
      assert ExDatalog.Value.equal?(elem(hd(values), 0), Decimal.new("1"))
    end
  end

  test "a bound Decimal matches a callback result of 1.00" do
    program =
      Program.new()
      |> Program.add_relation("src", [:decimal])
      |> Program.add_relation("out", [:decimal])
      |> Program.add_fact("src", [Decimal.new("1")])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("Y")]),
          [
            {:positive, Atom.new("src", [Term.var("Y")])},
            {:callback, Callback.new(Preds, :decimal_100, [Term.var("Y")], Term.var("Y"))}
          ]
        )
      )

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert Knowledge.get(knowledge, "out") |> MapSet.size() == 1
  end

  test "negative zero from a callback is canonical" do
    program = callback_program(:decimal_neg_zero, [:decimal])
    {:ok, knowledge} = ExDatalog.materialize(program)
    [{value}] = knowledge |> Knowledge.get("out") |> MapSet.to_list()
    assert value == Decimal.new("0")
  end

  test "list elements compare equal after Decimal canonicalization" do
    assert ExDatalog.Value.equal?([Decimal.new("1.00")], [Decimal.new("1")])
  end

  test "Decimal overflow is a structured arithmetic_limit error" do
    huge = Decimal.new("1" <> String.duplicate("0", 600))

    program =
      Program.new()
      |> Program.add_relation("n", [:decimal, :decimal])
      |> Program.add_relation("out", [:decimal])
      |> Program.add_fact("n", [huge, huge])
      |> Program.add_rule(
        Rule.new(
          Atom.new("out", [Term.var("Z")]),
          [{:positive, Atom.new("n", [Term.var("X"), Term.var("Y")])}],
          [Constraint.mul(Term.var("X"), Term.var("Y"), Term.var("Z"))]
        )
      )

    assert {:error, %ExDatalog.EvaluationError{reason: :arithmetic_limit}} =
             ExDatalog.materialize(program)
  end

  test "a list constant that contains a float is rejected" do
    program = Program.new() |> Program.add_relation("src", [:any])

    assert {:error, message} =
             Program.add_rule(
               program,
               Rule.new(
                 Atom.new("src", [{:const, [1.0]}]),
                 [{:positive, Atom.new("src", [Term.var("X")])}]
               )
             )

    assert message =~ "invalid term"

    raw = %{
      program
      | rules: [
          Rule.new(
            Atom.new("src", [{:const, [1.0]}]),
            [{:positive, Atom.new("src", [Term.var("X")])}]
          )
        ]
    }

    assert {:error, errors} = ExDatalog.validate(raw)
    assert Enum.any?(errors, &(&1.kind == :invalid_term))
  end

  test "a query parameter in a builder rule is rejected" do
    program =
      Program.new()
      |> Program.add_relation("src", [:atom])
      |> Program.add_relation("out", [:atom])

    rule =
      Rule.new(
        Atom.new("out", [Term.var("X")]),
        [{:positive, Atom.new("src", [{:param, "who"}])}]
      )

    assert {:error, message} = Program.add_rule(program, rule)
    assert message =~ "invalid term"

    assert {:error, errors} = ExDatalog.validate(%{program | rules: [rule]})
    assert Enum.any?(errors, &(&1.kind == :invalid_term))
  end

  defmodule TypedPredSchema do
    use ExDatalog.Schema

    predicate(:positive?, Preds, :echo, [:integer], :boolean)

    relation :n do
      field(:v, :any)
    end

    relation :out do
      field(:v, :any)
    end

    fact(n("x"))

    rule out(V) do
      n(V)
      positive?(V)
    end
  end

  test "declared callback argument types are enforced at runtime" do
    assert {:error, %ExDatalog.EvaluationError{reason: :type_mismatch}} =
             TypedPredSchema.materialize()
  end

  test "unknown predicate argument types are a compile error" do
    assert_raise ExDatalog.DSL.CompileError, ~r/unknown argument type/, fn ->
      Code.compile_string("""
      defmodule BadArgType#{System.unique_integer([:positive])} do
        use ExDatalog.Schema
        predicate :p, Enum, :count, [:banana], :boolean
        relation :n do
          field :v, :integer
        end
      end
      """)
    end
  end

  describe "Decimal digit limit" do
    defp limit_result(rows, types, constraint, opts) do
      program =
        Program.new()
        |> Program.add_relation("n", types)
        |> Program.add_relation("out", [:any])

      vars = Enum.take([Term.var("X"), Term.var("Y")], length(types))

      rows
      |> Enum.reduce(program, &Program.add_fact(&2, "n", &1))
      |> Program.add_rule(
        Rule.new(Atom.new("out", [Term.var("Z")]), [{:positive, Atom.new("n", vars)}], [
          constraint
        ])
      )
      |> ExDatalog.materialize(opts)
    end

    for op <- [:sum, :avg], explain? <- [false, true] do
      test "#{op} past the limit is arithmetic_limit, explain: #{explain?}" do
        rows = [[Decimal.new("1E600")], [Decimal.new("1E-600")]]
        constraint = apply(Constraint, unquote(op), [Term.var("X"), Term.var("Z")])

        assert {:error, %ExDatalog.EvaluationError{reason: :arithmetic_limit, rule_id: 0}} =
                 limit_result(rows, [:decimal], constraint, explain: unquote(explain?))
      end
    end

    test "avg of integers too long for a Decimal is arithmetic_limit" do
      rows = [[Integer.pow(10, 1_100) + 1]]

      assert {:error, %ExDatalog.EvaluationError{reason: :arithmetic_limit}} =
               limit_result(rows, [:integer], Constraint.avg(Term.var("X"), Term.var("Z")), [])
    end

    test "an integer too long to promote is arithmetic_limit" do
      rows = [[Integer.pow(10, 1_100) + 1, Decimal.new("1.5")]]
      constraint = Constraint.add(Term.var("X"), Term.var("Y"), Term.var("Z"))

      assert {:error, %ExDatalog.EvaluationError{reason: :arithmetic_limit}} =
               limit_result(rows, [:integer, :decimal], constraint, [])
    end

    test "comparing a long integer with a Decimal is exact and has no limit" do
      program =
        Program.new()
        |> Program.add_relation("n", [:integer, :decimal])
        |> Program.add_relation("out", [:decimal])
        |> Program.add_fact("n", [Integer.pow(10, 1_100) + 1, Decimal.new("1.5")])
        |> Program.add_fact("n", [1, Decimal.new("2.5")])
        |> Program.add_rule(
          Rule.new(
            Atom.new("out", [Term.var("Y")]),
            [{:positive, Atom.new("n", [Term.var("X"), Term.var("Y")])}],
            [Constraint.gt(Term.var("X"), Term.var("Y"))]
          )
        )

      assert {:ok, knowledge} = ExDatalog.materialize(program)
      assert Knowledge.get(knowledge, "out") == MapSet.new([{Decimal.new("1.5")}])
    end
  end

  describe "callback argument type count" do
    for {types, label} <- [{[], "too few"}, {[:integer, :integer], "too many"}] do
      test "#{label} declared types are a validation error" do
        callback = %{
          Callback.new(Preds, :echo, [Term.var("X")], Term.var("Y"))
          | arg_types: unquote(types)
        }

        program =
          Program.new()
          |> Program.add_relation("src", [:integer])
          |> Program.add_relation("out", [:integer])
          |> Program.add_rule(
            Rule.new(Atom.new("out", [Term.var("Y")]), [
              {:positive, Atom.new("src", [Term.var("X")])},
              {:callback, callback}
            ])
          )

        assert {:error, [%{kind: :invalid_callback, message: message}]} =
                 ExDatalog.validate(program)

        assert message =~ "declared argument types"
      end
    end
  end
end
