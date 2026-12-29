defmodule ExDatalog.ProvenanceTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{Atom, Callback, Constraint, Explain, Program, Rule, Term}

  test "a fact keeps every independent derivation" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("bridge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_fact("edge", [:a, :b])
      |> Program.add_fact("bridge", [:a, :b])
      |> Program.add_rule(path_rule("edge"))
      |> Program.add_rule(path_rule("bridge"))
      |> ExDatalog.materialize(explain: true)

    {:ok, trees} = Explain.explain_all(knowledge, "path", {:a, :b})
    assert Enum.map(trees, & &1.rule_id) |> Enum.sort() == [0, 1]

    assert Enum.map(trees, & &1.grounds) |> Enum.sort() == [
             [{"bridge", {:a, :b}}],
             [{"edge", {:a, :b}}]
           ]
  end

  test "a conjunction records the grounded body, not every tuple of the relation" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_fact("edge", [:a, :b])
      |> Program.add_fact("edge", [:b, :c])
      |> Program.add_fact("edge", [:a, :d])
      |> Program.add_rule(
        Rule.new(
          Atom.new("path", [Term.var("X"), Term.var("Z")]),
          [
            {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])},
            {:positive, Atom.new("edge", [Term.var("Y"), Term.var("Z")])}
          ]
        )
      )
      |> ExDatalog.materialize(explain: true)

    {:ok, tree} = Explain.explain(knowledge, "path", {:a, :c})
    assert tree.grounds == [{"edge", {:a, :b}}, {"edge", {:b, :c}}]
    refute {"edge", {:a, :d}} in tree.grounds
  end

  test "a shared prerequisite has the same id in both derivations" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_relation("ancestor", [:atom, :atom])
      |> Program.add_facts([
        {"parent", [:a, :b]},
        {"parent", [:b, :c]},
        {"parent", [:b, :d]},
        {"parent", [:c, :e]},
        {"parent", [:d, :e]}
      ])
      |> Program.add_rule(base_ancestor())
      |> Program.add_rule(recursive_ancestor())
      |> ExDatalog.materialize(explain: true)

    {:ok, trees} = Explain.explain_all(knowledge, "ancestor", {:a, :e})

    assert Enum.map(trees, & &1.grounds) |> Enum.sort() == [
             [{"ancestor", {:a, :c}}, {"parent", {:c, :e}}],
             [{"ancestor", {:a, :d}}, {"parent", {:d, :e}}]
           ]

    shared =
      Enum.map(trees, fn tree ->
        tree |> nodes() |> Enum.find(&(&1.id == {"ancestor", {:a, :b}}))
      end)

    assert [%Explain.Node{} = left, %Explain.Node{} = right] = shared
    assert left == right
    assert left.grounds == [{"parent", {:a, :b}}]
  end

  test "a recursive cycle terminates and is not a base proof" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_relation("ancestor", [:atom, :atom])
      |> Program.add_fact("parent", [:a, :b])
      |> Program.add_fact("parent", [:b, :a])
      |> Program.add_rule(base_ancestor())
      |> Program.add_rule(right_recursive_ancestor())
      |> ExDatalog.materialize(explain: true)

    {:ok, trees} = Explain.explain_all(knowledge, "ancestor", {:a, :b})
    assert Enum.any?(trees, &(&1.grounds == [{"parent", {:a, :b}}] and cycle_nodes(&1) == []))

    cycled = Enum.filter(trees, &(cycle_nodes(&1) != []))
    assert cycled != []

    assert Enum.all?(List.flatten(Enum.map(cycled, &cycle_nodes/1)), fn node ->
             node.cycle and node.rule_id == nil and node.children == []
           end)
  end

  test "derived relations are the same with and without explain" do
    for seed <- 1..20 do
      :rand.seed(:exsss, {seed, seed, seed})
      edges = for a <- 1..6, b <- 1..6, :rand.uniform(3) == 1, do: {"edge", [a, b]}

      program =
        Program.new()
        |> Program.add_relation("edge", [:integer, :integer])
        |> Program.add_relation("path", [:integer, :integer])
        |> Program.add_facts(edges)
        |> Program.add_rule(
          Rule.new(Atom.new("path", [Term.var("X"), Term.var("Y")]), [
            {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}
          ])
        )
        |> Program.add_rule(
          Rule.new(Atom.new("path", [Term.var("X"), Term.var("Z")]), [
            {:positive, Atom.new("path", [Term.var("X"), Term.var("Y")])},
            {:positive, Atom.new("path", [Term.var("Y"), Term.var("Z")])}
          ])
        )

      {:ok, plain} = ExDatalog.materialize(program)
      {:ok, explained} = ExDatalog.materialize(program, explain: true)
      assert plain.relations == explained.relations

      for tuple <- explained.relations["path"] do
        assert {:ok, [_ | _]} = Explain.explain_all(explained, "path", tuple)
      end
    end
  end

  test "negative atoms and constraints are not grounds" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("person", [:atom, :integer])
      |> Program.add_relation("banned", [:atom])
      |> Program.add_relation("adult", [:atom])
      |> Program.add_facts([
        {"person", [:ann, 30]},
        {"person", [:bob, 12]},
        {"person", [:cid, 40]},
        {"banned", [:cid]}
      ])
      |> Program.add_rule(
        Rule.new(
          Atom.new("adult", [Term.var("P")]),
          [
            {:positive, Atom.new("person", [Term.var("P"), Term.var("A")])},
            {:negative, Atom.new("banned", [Term.var("P")])}
          ],
          [Constraint.gte(Term.var("A"), Term.const(18))]
        )
      )
      |> ExDatalog.materialize(explain: true)

    assert {:ok, tree} = Explain.explain(knowledge, "adult", {:ann})
    assert tree.grounds == [{"person", {:ann, 30}}]
    assert tree.children == [:base_fact]
    assert {:error, :not_found} = Explain.explain(knowledge, "adult", {:cid})
  end

  test "explain does not run callbacks a second time" do
    :persistent_term.put({__MODULE__, :calls}, :counters.new(1, []))

    program =
      Program.new()
      |> Program.add_relation("n", [:integer])
      |> Program.add_relation("m", [:integer])
      |> Program.add_facts(Enum.map(1..10, &{"n", [&1]}))
      |> Program.add_rule(
        Rule.new(Atom.new("m", [Term.var("X")]), [
          {:positive, Atom.new("n", [Term.var("X")])},
          {:callback, Callback.new(__MODULE__, :counted?, [Term.var("X")])}
        ])
      )

    calls =
      for explain <- [false, true] do
        counter = :persistent_term.get({__MODULE__, :calls})
        :counters.put(counter, 1, 0)
        {:ok, _} = ExDatalog.materialize(program, explain: explain)
        :counters.get(counter, 1)
      end

    assert calls == [10, 10]
  end

  test "an aggregate fact has one derivation with an empty body" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("emp", [:atom, :atom])
      |> Program.add_relation("dept_count", [:atom, :integer])
      |> Program.add_facts([{"emp", [:alice, :eng]}, {"emp", [:bob, :eng]}])
      |> Program.add_rule(
        Rule.new(
          Atom.new("dept_count", [Term.var("D"), Term.var("N")]),
          [{:positive, Atom.new("emp", [Term.var("E"), Term.var("D")])}],
          [Constraint.count(Term.var("E"), Term.var("N"))]
        )
      )
      |> ExDatalog.materialize(explain: true)

    assert [%{rule_id: 0, body: []}] = knowledge.provenance.fact_origins["dept_count"][{:eng, 2}]

    assert {:ok, [%Explain.Node{grounds: [], children: []}]} =
             Explain.explain_all(knowledge, "dept_count", {:eng, 2})
  end

  test "explain_all on base, unknown, and unexplained knowledge" do
    program = ancestor_program()
    {:ok, knowledge} = ExDatalog.materialize(program, explain: true)
    {:ok, plain} = ExDatalog.materialize(program)

    assert {:ok, [:base_fact]} = Explain.explain_all(knowledge, "parent", {:a, :b})
    assert {:error, :not_found} = Explain.explain_all(knowledge, "parent", {:z, :z})
    assert {:error, :no_provenance} = Explain.explain_all(plain, "ancestor", {:a, :b})
  end

  test "a body fact without a recorded origin is marked missing" do
    {:ok, knowledge} = ancestor_program() |> ExDatalog.materialize(explain: true)

    origins = knowledge.provenance.fact_origins
    origins = put_in(origins, ["parent"], Map.delete(origins["parent"], {:a, :b}))
    knowledge = put_in(knowledge.provenance.fact_origins, origins)

    {:ok, tree} = Explain.explain(knowledge, "ancestor", {:a, :b})
    assert [%Explain.Node{missing: true, cycle: false, rule_id: nil}] = tree.children
  end

  def counted?(_x) do
    :counters.add(:persistent_term.get({__MODULE__, :calls}), 1, 1)
    true
  end

  defp path_rule(relation) do
    Rule.new(
      Atom.new("path", [Term.var("X"), Term.var("Y")]),
      [{:positive, Atom.new(relation, [Term.var("X"), Term.var("Y")])}]
    )
  end

  defp ancestor_program do
    Program.new()
    |> Program.add_relation("parent", [:atom, :atom])
    |> Program.add_relation("ancestor", [:atom, :atom])
    |> Program.add_fact("parent", [:a, :b])
    |> Program.add_fact("parent", [:a, :c])
    |> Program.add_fact("parent", [:b, :d])
    |> Program.add_fact("parent", [:c, :d])
    |> Program.add_rule(base_ancestor())
    |> Program.add_rule(recursive_ancestor())
  end

  defp base_ancestor do
    Rule.new(
      Atom.new("ancestor", [Term.var("X"), Term.var("Y")]),
      [{:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])}]
    )
  end

  defp right_recursive_ancestor do
    Rule.new(
      Atom.new("ancestor", [Term.var("X"), Term.var("Z")]),
      [
        {:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])},
        {:positive, Atom.new("ancestor", [Term.var("Y"), Term.var("Z")])}
      ]
    )
  end

  defp recursive_ancestor do
    Rule.new(
      Atom.new("ancestor", [Term.var("X"), Term.var("Z")]),
      [
        {:positive, Atom.new("ancestor", [Term.var("X"), Term.var("Y")])},
        {:positive, Atom.new("parent", [Term.var("Y"), Term.var("Z")])}
      ]
    )
  end

  test "explain records ground tuples for wildcard body atoms" do
    {:ok, knowledge} =
      Program.new()
      |> Program.add_relation("trade", [:atom, :atom])
      |> Program.add_relation("book", [:atom])
      |> Program.add_fact("trade", [:t1, :alpha])
      |> Program.add_rule(
        Rule.new(
          Atom.new("book", [Term.var("B")]),
          [{:positive, Atom.new("trade", [:wildcard, Term.var("B")])}]
        )
      )
      |> ExDatalog.materialize(explain: true)

    {:ok, tree} = Explain.explain(knowledge, "book", {:alpha})
    assert tree.grounds == [{"trade", {:t1, :alpha}}]
  end

  defp nodes(:base_fact), do: []

  defp nodes(%Explain.Node{children: children} = node) do
    [node | Enum.flat_map(children, &nodes/1)]
  end

  defp cycle_nodes(:base_fact), do: []
  defp cycle_nodes(%Explain.Node{cycle: true} = node), do: [node]

  defp cycle_nodes(%Explain.Node{children: children}) do
    Enum.flat_map(children, &cycle_nodes/1)
  end

  describe "variables named like generated wildcards" do
    for name <- ["__wildcard_x", "__wildcard_0", "__wildcard_1"], explain? <- [false, true] do
      test "#{name} binds like any other variable, explain: #{explain?}" do
        user = {:var, unquote(name)}

        program =
          ExDatalog.Program.new()
          |> ExDatalog.Program.add_relation("a", [:integer, :integer, :integer])
          |> ExDatalog.Program.add_relation("o", [:integer])
          |> ExDatalog.Program.add_fact("a", [1, 2, 3])
          |> ExDatalog.Program.add_rule(
            ExDatalog.Rule.new(ExDatalog.Atom.new("o", [user]), [
              {:positive, ExDatalog.Atom.new("a", [:wildcard, user, :wildcard])}
            ])
          )

        assert {:ok, knowledge} = ExDatalog.materialize(program, explain: unquote(explain?))
        assert ExDatalog.Knowledge.get(knowledge, "o") == MapSet.new([{2}])

        if unquote(explain?) do
          assert [%{body: [{"a", {1, 2, 3}}]}] = knowledge.provenance.fact_origins["o"][{2}]
        end
      end
    end
  end
end
