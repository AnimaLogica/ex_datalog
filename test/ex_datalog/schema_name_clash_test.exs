defmodule ExDatalog.SchemaNameClashTest do
  use ExUnit.Case, async: true

  alias ExDatalog.DSL.CompileError
  alias ExDatalog.Knowledge

  defp compile(name, body) do
    Code.compile_string("""
    defmodule ExDatalog.SchemaNameClashTest.#{name} do
      use ExDatalog.Schema
      #{body}
    end
    """)
  end

  defp relation(name, arity) do
    fields = Enum.map_join(1..arity, "\n", &"field(:f#{&1}, :any)")
    "relation :#{name} do\n#{fields}\nend\n"
  end

  for {op, arity, kind} <- [
        {:member, 2, "constraint"},
        {:gt, 2, "constraint"},
        {:contains, 2, "constraint"},
        {:add, 3, "constraint"},
        {:is_atom, 1, "constraint"},
        {:count, 2, "aggregate"},
        {:max, 2, "aggregate"},
        {:group_by, 2, "clause"}
      ] do
    test "a rule that calls relation #{op}/#{arity} is a compile error" do
      op = unquote(op)
      arity = unquote(arity)
      args = Enum.map_join(1..arity, ", ", &"V#{&1}")

      body =
        relation(op, arity) <>
          relation(:out, 1) <> "rule out(V1) do\n#{op}(#{args})\nend"

      error = assert_raise CompileError, fn -> compile("Clash_#{op}", body) end

      assert Exception.message(error) =~
               "rule out/1: #{op}/#{arity} is ambiguous because relation :#{op} has the " <>
                 "same name as the built-in #{op} #{unquote(kind)}; rename the relation"
    end
  end

  test "a clash at an arity the constraint does not support names the relation" do
    body =
      relation(:member, 3) <> relation(:out, 1) <> "rule out(X) do\nmember(X, Y, Z)\nend"

    assert_raise CompileError, ~r{member/3 is ambiguous because relation :member}, fn ->
      compile("ClashOddArity", body)
    end
  end

  test "a relation declared after the rule is still caught" do
    body =
      relation(:out, 1) <> "rule out(X) do\nmember(X, Y)\nend\n" <> relation(:member, 2)

    assert_raise CompileError, ~r/relation :member has the same name/, fn ->
      compile("ClashLate", body)
    end
  end

  test "a conjunctive query body is checked" do
    body =
      relation(:member, 2) <>
        "query :groups, [:who] do\nfind(G)\nwhere do\nmember(W, G)\neq(W, param(:who))\nend\nend"

    assert_raise CompileError, ~r{query groups: member/2 is ambiguous}, fn ->
      compile("ClashQuery", body)
    end
  end

  test "predicates are checked, counting the result of a value predicate" do
    boolean = "predicate :contains, String, :contains?, [:string, :string], :boolean\n"
    value = "predicate :add, Kernel, :+, [:integer, :integer], :value\n"
    base = relation(:pair, 2) <> relation(:out, 1)

    assert_raise CompileError, ~r/predicate :contains .* rename the predicate/, fn ->
      compile(
        "ClashBoolean",
        base <> boolean <> "rule out(X) do\npair(X, Y)\ncontains(X, Y)\nend"
      )
    end

    assert_raise CompileError, ~r{add/3 is ambiguous because predicate :add}, fn ->
      compile("ClashValue", base <> value <> "rule out(Z) do\npair(X, Y)\nadd(X, Y, Z)\nend")
    end
  end

  defmodule Unambiguous do
    use ExDatalog.Schema

    relation :user do
      field(:name, :atom)
    end

    relation :member do
      field(:name, :atom)
      field(:group, :atom)
    end

    relation :sum do
      field(:a, :atom)
      field(:b, :atom)
      field(:c, :atom)
    end

    relation :outsider do
      field(:name, :atom)
    end

    relation :total do
      field(:name, :atom)
    end

    fact(user(:alice))
    fact(user(:bob))
    fact(sum(:x, :y, :z))

    # Head, negation, and lookup query never read the name as a built-in.
    rule member(U, :staff) do
      user(U)
      member(U, [:alice, :carol])
    end

    rule outsider(U) do
      user(U)
      not_(member(U, :staff))
    end

    # The aggregate is sum/2, so sum/3 is a relation.
    rule total(C) do
      sum(_, _, C)
    end

    query :staff do
      find(U)
      where(member(U, :staff))
    end
  end

  test "a shared name still works wherever it is unambiguous" do
    {:ok, knowledge} = Unambiguous.materialize()

    assert Unambiguous.query(:staff, knowledge) == [:alice]
    assert Knowledge.get(knowledge, "outsider") == MapSet.new([{:bob}])
    assert Knowledge.get(knowledge, "total") == MapSet.new([{:z}])
  end
end
