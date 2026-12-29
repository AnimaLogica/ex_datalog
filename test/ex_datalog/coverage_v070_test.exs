defmodule ExDatalog.CoverageV070Test do
  use ExUnit.Case, async: true

  alias ExDatalog.{
    Atom,
    Callback,
    Constraint,
    EvaluationError,
    Knowledge,
    Options,
    Program,
    Query,
    Rule,
    Term,
    Value
  }

  alias ExDatalog.Constraint.Context
  alias ExDatalog.Constraints.{Arithmetic, Comparison}
  alias ExDatalog.Engine.Deadline
  alias ExDatalog.IR.Constraint, as: IRConstraint

  defmodule Callbacks do
    def same(x), do: x
    def not_boolean(_x), do: :maybe
    def boom(x), do: throw({:callback_throw, x})
  end

  test "EvaluationError messages include stratum and detail" do
    bare = %EvaluationError{reason: :timeout}
    assert Exception.message(bare) == "evaluation failed: timeout"

    detailed = %EvaluationError{reason: :iteration_limit, stratum: 2, detail: :budget}
    assert Exception.message(detailed) =~ "in stratum 2"
    assert Exception.message(detailed) =~ ":budget"
  end

  test "Value helpers cover types, identity, and Decimal edge cases" do
    assert :decimal in Value.types()
    assert Value.type_of(1) == :integer
    assert Value.type_of(:a) == :atom
    assert Value.type_of(Decimal.new("1")) == :decimal
    assert Value.type_of(1.0) == :unsupported
    refute Value.matches_type?("1", :integer)
    assert Value.canonical([Decimal.new("1.0"), 2]) == [Decimal.new("1"), 2]
    assert {:error, :invalid_decimal} = Value.canonical_decimal(:nope)
    assert {:ok, canonical} = Value.decimal_from_string("1E+2")
    assert canonical == Decimal.new("100")
    assert_raise ArgumentError, fn -> Value.canonical(Decimal.new("NaN")) end
  end

  test "comparison covers strings, Decimals, mixed numbers, and incomparable terms" do
    ctx = %Context{}

    gt = %IRConstraint{op: :gt, left: {:var, "X"}, right: {:var, "Y"}, result: nil}
    lt = %IRConstraint{op: :lt, left: {:var, "X"}, right: {:var, "Y"}, result: nil}
    gte = %IRConstraint{op: :gte, left: {:var, "X"}, right: {:var, "Y"}, result: nil}

    assert {:ok, _} = Comparison.evaluate(gt, %{"X" => "b", "Y" => "a"}, ctx)
    assert {:ok, _} = Comparison.evaluate(lt, %{"X" => "a", "Y" => "b"}, ctx)
    assert {:ok, _} = Comparison.evaluate(gte, %{"X" => "a", "Y" => "a"}, ctx)

    left = Decimal.new("2.0")
    right = Decimal.new("1.5")
    assert {:ok, _} = Comparison.evaluate(gt, %{"X" => left, "Y" => right}, ctx)
    assert {:ok, _} = Comparison.evaluate(gt, %{"X" => 3, "Y" => right}, ctx)
    assert {:ok, _} = Comparison.evaluate(lt, %{"X" => left, "Y" => 3}, ctx)
    assert :filter = Comparison.evaluate(gt, %{"X" => :a, "Y" => 1}, ctx)
  end

  test "arithmetic covers Decimal division, mixed operands, and rejected domains" do
    ctx = %Context{}

    div_c = %IRConstraint{
      op: :div,
      left: {:var, "X"},
      right: {:var, "Y"},
      result: {:var, "Z"}
    }

    add_c = %IRConstraint{
      op: :add,
      left: {:var, "X"},
      right: {:var, "Y"},
      result: {:var, "Z"}
    }

    assert {:ok, %{"Z" => result}} =
             Arithmetic.evaluate(
               div_c,
               %{"X" => Decimal.new("1"), "Y" => Decimal.new("4")},
               ctx
             )

    assert result == Decimal.new("0.25")

    assert :filter =
             Arithmetic.evaluate(
               div_c,
               %{"X" => Decimal.new("1"), "Y" => Decimal.new("0")},
               ctx
             )

    assert {:ok, %{"Z" => mixed}} =
             Arithmetic.evaluate(add_c, %{"X" => 1, "Y" => Decimal.new("2.5")}, ctx)

    assert mixed == Decimal.new("3.5")
    assert :filter = Arithmetic.evaluate(add_c, %{"X" => :a, "Y" => 1}, ctx)

    assert :filter =
             Arithmetic.evaluate(
               add_c,
               %{"X" => 1, "Y" => 2, "Z" => :nope},
               ctx
             )
  end

  test "query validation and binding cover declared params, callbacks, and errors" do
    query =
      Query.new(
        params: ["who", {"limit", :integer}],
        find: ["Y"],
        body: [
          {:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])},
          {:callback, Callback.new(Callbacks, :same, [Term.var("Y")], Term.var("Y"))}
        ],
        constraints: []
      )

    assert {:error, %EvaluationError{}} = Query.bind(query, %{"who" => :alice})

    zero = Query.new(find: [], body: [{:positive, Atom.new("parent", [Term.var("X")])}])
    assert {:error, %EvaluationError{detail: :zero_column_query}} = Query.validate(zero)

    unused =
      Query.new(
        params: [{"who", :atom}, {"extra", :atom}],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:error, %EvaluationError{}} = Query.validate(unused)

    duplicate =
      Query.new(
        params: [{"who", :atom}, {"who", :atom}],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:error, %EvaluationError{detail: :duplicate_parameter}} = Query.validate(duplicate)

    program =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_fact("parent", [:alice, :bob])

    ok_query =
      Query.new(
        params: [who: :atom],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:ok, rows} = ExDatalog.query(program, ok_query, %{who: :alice})
    assert rows == MapSet.new([{:bob}])

    assert {:error, %EvaluationError{}} =
             ExDatalog.query(program, ok_query, %{1 => :alice})

    callback_query =
      Query.new(
        params: [{"who", :atom}],
        find: ["Y"],
        body: [
          {:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])},
          {:callback, Callback.new(Callbacks, :same, [Term.var("Y")], Term.var("Y"))}
        ]
      )

    assert {:ok, callback_rows} = ExDatalog.query(program, callback_query, %{"who" => :alice})
    assert callback_rows == MapSet.new([{:bob}])
  end

  test "callback evaluation covers unbound args, invalid results, and bound outputs" do
    alias ExDatalog.Constraints.BeamCallback
    alias ExDatalog.IR.Callback, as: IRCallback

    bool = %IRCallback{
      module: Callbacks,
      function: :not_boolean,
      args: [{:var, "X"}],
      result: nil
    }

    value = %IRCallback{
      module: Callbacks,
      function: :same,
      args: [{:var, "X"}],
      result: {:var, "Y"}
    }

    thrower = %IRCallback{
      module: Callbacks,
      function: :boom,
      args: [{:var, "X"}],
      result: nil
    }

    assert :filter = BeamCallback.apply_callback(bool, %{}, [])

    assert {:error, %EvaluationError{reason: :callback_result}} =
             BeamCallback.apply_callback(bool, %{"X" => 1}, [])

    assert {:ok, %{"X" => 1, "Y" => 1}} =
             BeamCallback.apply_callback(value, %{"X" => 1, "Y" => 1}, [])

    assert :filter = BeamCallback.apply_callback(value, %{"X" => 1, "Y" => 2}, [])

    assert {:error, %EvaluationError{reason: :callback_exception}} =
             BeamCallback.apply_callback(thrower, %{"X" => 1}, [])

    assert {:error, %EvaluationError{detail: {:invalid_callback_error, :nope}}} =
             BeamCallback.apply_callback(bool, %{"X" => 1}, callback_error: :nope)
  end

  test "integer avg, matching group_by, and aggregate validation errors" do
    program =
      Program.new()
      |> Program.add_relation("score", [:atom, :integer])
      |> Program.add_relation("avg_score", [:atom, :decimal])
      |> Program.add_fact("score", [:a, 2])
      |> Program.add_fact("score", [:a, 4])
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("avg_score", [Term.var("D"), Term.var("M")]),
          [{:positive, Atom.new("score", [Term.var("D"), Term.var("S")])}],
          [Constraint.avg(Term.var("S"), Term.var("M"))]
        )
        | group_by: ["D"]
      })

    {:ok, knowledge} = ExDatalog.materialize(program)
    assert {:a, Value.canonical(Decimal.new("3"))} in Knowledge.get(knowledge, "avg_score")

    duplicate_outputs =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("stats", [:atom, :integer])
      |> Program.add_rule(
        Rule.new(
          Atom.new("stats", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [
            Constraint.count(Term.var("E"), Term.var("N")),
            Constraint.count(Term.var("D"), Term.var("N"))
          ]
        )
      )

    assert {:error, errors} = ExDatalog.validate(duplicate_outputs)
    assert Enum.any?(errors, &(&1.kind == :aggregate_output_bound))

    bad_group =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("stats", [:atom, :integer])
      |> Program.add_rule(%{
        Rule.new(
          Atom.new("stats", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
        | group_by: ["E"]
      })

    assert {:error, group_errors} = ExDatalog.validate(bad_group)
    assert Enum.any?(group_errors, &(&1.kind == :invalid_group_by))
  end

  test "validator, options, deadline, and pipe-friendly error clauses" do
    invalid = %Program{
      relations: %{"n" => %{arity: 1, types: [:banana]}},
      facts: [],
      rules: []
    }

    assert {:error, errors} = ExDatalog.validate(invalid)
    assert Enum.any?(errors, &(&1.kind == :invalid_type))

    assert {:error, %EvaluationError{detail: :options_must_be_a_keyword_list}} =
             Options.validate(%{})

    assert {:error, _} = ExDatalog.materialize(Program.new(), timeout_ms: 10, bogus: true)
    assert {:error, :nope} = ExDatalog.validate({:error, :nope})
    assert {:error, :nope} = ExDatalog.compile({:error, :nope})
    assert {:error, :nope} = ExDatalog.materialize({:error, :nope}, [])
    assert {:error, _} = Program.add_relation({:error, "bad"}, "n", [:integer])
    assert {:error, _} = Program.add_internal_relation({:error, "bad"}, "__q", [:any])
    assert {:error, _} = Program.add_fact({:error, "bad"}, {"n", [1]})
    assert {:error, _} = Program.add_facts({:error, "bad"}, [])

    Deadline.put(System.monotonic_time(:millisecond) - 1)
    assert catch_throw(Deadline.check!()) == {:eval_timeout}
    Deadline.clear()
    assert Deadline.check!() == :ok
  end

  test "abduction spike reports candidate limits, empty questions, and callbacks" do
    program = ExDatalog.AbductionSpike.eligibility_program()

    assert %{status: :incomplete, stats: %{reason: :max_candidates}} =
             ExDatalog.AbductionSpike.abduce(program, {"eligible", {:alice}},
               abducibles: ExDatalog.AbductionSpike.eligibility_abducibles(),
               max_candidates: 0
             )

    assert ExDatalog.AbductionSpike.next_question([]) == nil

    callback_program =
      Program.new()
      |> Program.add_relation("p", [:atom])
      |> Program.add_rule(
        Rule.new(
          Atom.new("p", [Term.var("X")]),
          [{:callback, Callback.new(Callbacks, :same, [Term.const(:alice)], Term.var("X"))}]
        )
      )

    assert %{status: :unsupported} =
             ExDatalog.AbductionSpike.abduce(callback_program, {"p", {:alice}})
  end

  test "schema helpers reject mismatched query arities and compile-time query errors" do
    defmodule QueryAritySchema do
      use ExDatalog.Schema

      relation :parent do
        field(:parent, :atom)
        field(:child, :atom)
      end

      query :kids do
        find(Y)
        where(parent(:alice, Y))
      end

      query :kids_of, [:who] do
        find(Y)

        where do
          parent(Who, Y)
          eq(Who, param(:who))
        end
      end
    end

    {:ok, knowledge} = QueryAritySchema.materialize()

    assert_raise ArgumentError, ~r/single-relation lookup/, fn ->
      QueryAritySchema.query(:kids, knowledge, %{})
    end

    assert_raise ArgumentError, ~r/parameterized/, fn ->
      QueryAritySchema.query(:kids_of, knowledge)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/aggregates are not allowed/, fn ->
      Code.compile_string("""
      defmodule QueryAggErr do
        use ExDatalog.Schema
        relation :emp do
          field(:name, :atom)
          field(:dept, :atom)
        end
        query :counts, [] do
          find D, N
          where do
            emp(E, D)
            count(E, N)
          end
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/invalid parameter type/, fn ->
      Code.compile_string("""
      defmodule QueryBadTypeErr do
        use ExDatalog.Schema
        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end
        query :kids, [who: :banana] do
          find Y
          where do
            parent(Who, Y)
            eq(Who, param(:who))
          end
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/conflicting types/, fn ->
      Code.compile_string("""
      defmodule QueryConflictErr do
        use ExDatalog.Schema
        relation :n do
          field(:v, :integer)
        end
        relation :s do
          field(:v, :string)
        end
        query :both, [] do
          find X
          where do
            n(X)
            s(Y)
            eq(X, param(:p))
            eq(Y, param(:p))
          end
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/missing `find` clause/, fn ->
      Code.compile_string("""
      defmodule QueryMissingFindErr do
        use ExDatalog.Schema
        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end
        query :kids, [:who] do
          where do
            parent(Who, Y)
          end

          where do
            parent(:alice, Y)
          end
        end
      end
      """)
    end

    Code.compile_string("""
    defmodule ParamInRuleErr do
      use ExDatalog.Schema
      relation :parent do
        field(:parent, :atom)
        field(:child, :atom)
      end
      rule parent(X, Y) do
        parent(param(:who), Y)
      end
    end
    """)

    assert_raise ExDatalog.DSL.CompileError, ~r/param\/1 is only valid in query bodies/, fn ->
      apply(ParamInRuleErr, :program, [])
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/invalid decimal literal/, fn ->
      Code.compile_string("""
      defmodule BadDecimalErr do
        use ExDatalog.Schema
        relation :n do
          field(:v, :decimal)
        end
        fact(n(decimal("nope")))
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/invalid group_by/, fn ->
      Code.compile_string("""
      defmodule BadGroupByErr do
        use ExDatalog.Schema
        relation :emp do
          field(:name, :atom)
          field(:dept, :atom)
        end
        relation :stats do
          field(:dept, :atom)
          field(:n, :integer)
        end
        rule stats(D, N) do
          emp(E, D)
          count(E, N)
          group_by(1)
        end
      end
      """)
    end
  end

  test "schema queries accept constants, negation, and group_by" do
    defmodule QueryConstSchema do
      use ExDatalog.Schema

      relation :item do
        field(:id, :integer)
        field(:name, :string)
      end

      relation :blocked do
        field(:id, :integer)
      end

      relation :score do
        field(:dept, :atom)
        field(:n, :integer)
      end

      relation :avg_score do
        field(:dept, :atom)
        field(:mean, :decimal)
      end

      fact(item(1, "alpha"))
      fact(item(2, "beta"))
      fact(blocked(2))
      fact(score(:eng, 2))
      fact(score(:eng, 4))

      query :named, [] do
        find(Name)

        where do
          item(Id, Name)
          not_(blocked(Id))
          eq(Name, "alpha")
        end
      end

      rule avg_score(D, M) do
        score(D, N)
        avg(N, M)
        group_by(D)
      end
    end

    {:ok, knowledge} = QueryConstSchema.materialize()
    assert {:eng, Value.canonical(Decimal.new("3"))} in Knowledge.get(knowledge, "avg_score")
    assert {:ok, rows} = QueryConstSchema.query(:named, knowledge, %{})
    assert rows == MapSet.new([{"alpha"}])
  end

  test "schema compile errors cover remaining query and relation paths" do
    defmodule WildcardQuerySchema do
      use ExDatalog.Schema

      relation :parent do
        field(:parent, :atom)
        field(:child, :atom)
      end

      relation :flag do
        field(:ok, :atom)
      end

      fact(parent(:alice, :bob))
      fact(flag(:yes))

      query :any_parent do
        find(P)
        where(parent(P, _))
      end

      query :yes do
        find(Ok)
        where(flag(Ok))
      end

      rule flag(:yes) do
        flag(:yes)
      end
    end

    {:ok, knowledge} = WildcardQuerySchema.materialize()
    assert WildcardQuerySchema.query(:any_parent, knowledge) == [:alice]
    assert WildcardQuerySchema.query(:yes, knowledge) == [:yes]

    assert_raise ExDatalog.DSL.CompileError, ~r/zero-arity relations are not supported/, fn ->
      Code.compile_string("""
      defmodule ZeroArityErr do
        use ExDatalog.Schema
        relation :flag do
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/rule head must be a relation call/, fn ->
      Code.compile_string("""
      defmodule BadHeadErr do
        use ExDatalog.Schema
        relation :flag do
          field(:ok, :atom)
        end
        rule 1 do
          flag(:yes)
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/unsupported term in DSL/, fn ->
      Code.compile_string("""
      defmodule BadTermErr do
        use ExDatalog.Schema
        relation :n do
          field(:v, :integer)
        end
        rule n(X) do
          n({1, 2})
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/unsupported constraint/, fn ->
      Code.compile_string("""
      defmodule BadConstraintErr do
        use ExDatalog.Schema
        relation :n do
          field(:v, :integer)
        end
        relation :out do
          field(:v, :integer)
        end
        rule out(X) do
          n(X)
          gt(X)
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/unsupported clause/, fn ->
      Code.compile_string("""
      defmodule BadQueryClauseErr do
        use ExDatalog.Schema
        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end
        query :kids, [:who] do
          find(Y)
          foo(1)
          where do
            parent(Who, Y)
          end
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/need `find` and `where do` clauses/, fn ->
      Code.compile_string("""
      defmodule MissingWhereDoErr do
        use ExDatalog.Schema
        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end
        query :kids, [:who] do
          find(Y)
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/invalid parameter/, fn ->
      Code.compile_string("""
      defmodule BadParamErr do
        use ExDatalog.Schema
        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end
        query :kids, ["who"] do
          find(Y)
          where do
            parent(Who, Y)
          end
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/declared/, fn ->
      Code.compile_string("""
      defmodule DeclaredConflictErr do
        use ExDatalog.Schema
        relation :n do
          field(:v, :integer)
        end
        query :nums, [p: :string] do
          find(X)
          where do
            n(X)
            eq(X, param(:p))
          end
        end
      end
      """)
    end

    assert_raise ExDatalog.DSL.CompileError, ~r/unbound_projection|missing|query/, fn ->
      Code.compile_string("""
      defmodule UnboundFindErr do
        use ExDatalog.Schema
        relation :parent do
          field(:parent, :atom)
          field(:child, :atom)
        end
        query :kids, [] do
          find(Z)
          where do
            parent(:alice, Y)
          end
        end
      end
      """)
    end
  end
end
