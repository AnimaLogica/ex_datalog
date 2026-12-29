defmodule ExDatalog.SchemaQueryErrorsTest do
  use ExUnit.Case, async: true
  alias ExDatalog.{Knowledge, Value}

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

  test "a zero-arity generated query rejects a parameter map" do
    {:ok, knowledge} = QueryAritySchema.materialize()

    assert_raise ArgumentError, ~r/single-relation lookup/, fn ->
      QueryAritySchema.query(:kids, knowledge, %{})
    end
  end

  test "a parameterized generated query requires a parameter map" do
    {:ok, knowledge} = QueryAritySchema.materialize()

    assert_raise ArgumentError, ~r/parameterized/, fn ->
      QueryAritySchema.query(:kids_of, knowledge)
    end
  end

  test "aggregates are not allowed in a DSL query" do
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
  end

  test "an unknown query parameter type is a compile error" do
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
  end

  test "a query parameter with conflicting inferred types is a compile error" do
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
  end

  test "a DSL query without find is a compile error" do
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
  end

  test "param/1 is rejected in a rule body" do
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
  end

  test "an invalid decimal literal is a compile error" do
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
  end

  test "a non-variable group_by is a compile error" do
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

  test "a DSL query accepts constants and negation" do
    {:ok, knowledge} = QueryConstSchema.materialize()
    assert {:ok, rows} = QueryConstSchema.query(:named, knowledge, %{})
    assert rows == MapSet.new([{"alpha"}])
  end

  test "a DSL aggregate rule accepts group_by" do
    {:ok, knowledge} = QueryConstSchema.materialize()
    assert {:eng, Value.canonical(Decimal.new("3"))} in Knowledge.get(knowledge, "avg_score")
  end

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

  test "a DSL query may use a wildcard in the body" do
    {:ok, knowledge} = WildcardQuerySchema.materialize()
    assert WildcardQuerySchema.query(:any_parent, knowledge) == [:alice]
  end

  test "a constant-head rule derives the named fact" do
    {:ok, knowledge} = WildcardQuerySchema.materialize()
    assert WildcardQuerySchema.query(:yes, knowledge) == [:yes]
  end

  test "zero-arity relations are rejected" do
    assert_raise ExDatalog.DSL.CompileError, ~r/zero-arity relations are not supported/, fn ->
      Code.compile_string("""
      defmodule ZeroArityErr do
        use ExDatalog.Schema
        relation :flag do
        end
      end
      """)
    end
  end

  test "a rule head must be a relation call" do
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
  end

  test "an unsupported DSL term is a compile error" do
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
  end

  test "an unsupported constraint is a compile error" do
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
  end

  test "an unsupported query clause is a compile error" do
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
  end

  test "a parameterized query without where do is a compile error" do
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
  end

  test "a string query parameter name is a compile error" do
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
  end

  test "a declared parameter type that conflicts with the body is a compile error" do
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
  end

  test "an unbound find variable is an unbound_projection compile error" do
    assert_raise ExDatalog.DSL.CompileError, ~r/unbound_projection/, fn ->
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

  test "a lookup query over a predicate name is a compile error" do
    assert_raise ExDatalog.DSL.CompileError, ~r/relation "big\?" is not declared/, fn ->
      Code.compile_string("""
      defmodule LookupPredicateQuery do
        use ExDatalog.Schema
        relation :n do
          field(:n, :integer)
        end
        predicate :big?, Kernel, :is_integer, [:integer], :boolean
        query :bigs do
          find(X)
          where(big?(X))
        end
      end
      """)
    end
  end
end
