defmodule ExDatalog.AbductionSpikeTest do
  use ExUnit.Case, async: true

  alias ExDatalog.{AbductionSpike, Program}

  defp h(pairs), do: MapSet.new(pairs)

  test "golden eligibility fixture" do
    program = AbductionSpike.eligibility_program()
    abducibles = AbductionSpike.eligibility_abducibles()
    goal = {"eligible", {:alice}}

    identity_only = AbductionSpike.abduce(program, goal, abducibles: abducibles)
    assert identity_only.status == :possible

    assert identity_only.hypotheses == [
             h([{"guarantor_verified", {:alice}}, {"residency_verified", {:alice}}]),
             h([{"income_verified", {:alice}}, {"residency_verified", {:alice}}])
           ]

    assert AbductionSpike.next_question(identity_only.hypotheses) ==
             {"residency_verified", {:alice}}

    residency =
      AbductionSpike.abduce(program, goal,
        abducibles: abducibles,
        confirmed: [{"residency_verified", {:alice}}]
      )

    assert residency.hypotheses == [
             h([{"guarantor_verified", {:alice}}]),
             h([{"income_verified", {:alice}}])
           ]

    rejected =
      AbductionSpike.abduce(program, goal,
        abducibles: abducibles,
        rejected: [{"residency_verified", {:alice}}]
      )

    assert rejected.status == :impossible
    assert rejected.hypotheses == []

    income =
      AbductionSpike.abduce(program, goal,
        abducibles: abducibles,
        confirmed: [{"income_verified", {:alice}}]
      )

    assert income.hypotheses == [h([{"residency_verified", {:alice}}])]

    guarantor =
      AbductionSpike.abduce(program, goal,
        abducibles: abducibles,
        confirmed: [{"residency_verified", {:alice}}],
        rejected: [{"income_verified", {:alice}}]
      )

    assert guarantor.hypotheses == [h([{"guarantor_verified", {:alice}}])]

    established =
      AbductionSpike.abduce(program, goal,
        abducibles: abducibles,
        confirmed: [
          {"residency_verified", {:alice}},
          {"guarantor_verified", {:alice}}
        ]
      )

    assert established.status == :established
    assert established.hypotheses == [MapSet.new()]

    assert %{status: :error, stats: %{reason: :contradictory_evidence}} =
             AbductionSpike.abduce(program, goal,
               abducibles: abducibles,
               confirmed: [{"residency_verified", {:alice}}],
               rejected: [{"residency_verified", {:alice}}]
             )
  end

  test "already true, no abducibles, zero budget, and derived candidates" do
    program =
      AbductionSpike.eligibility_program()
      |> Program.add_fact("residency_verified", [:alice])
      |> Program.add_fact("income_verified", [:alice])

    assert %{status: :established} =
             AbductionSpike.abduce(program, {"eligible", {:alice}},
               abducibles: AbductionSpike.eligibility_abducibles()
             )

    bare = AbductionSpike.eligibility_program()

    assert %{status: :impossible} =
             AbductionSpike.abduce(bare, {"eligible", {:alice}}, abducibles: %{})

    assert %{status: :incomplete, stats: %{reason: :zero_budget}} =
             AbductionSpike.abduce(bare, {"eligible", {:alice}},
               abducibles: AbductionSpike.eligibility_abducibles(),
               max_expansions: 0
             )

    assert %{status: :error, stats: %{reason: :derived_abducible}} =
             AbductionSpike.abduce(bare, {"eligible", {:alice}},
               abducibles: %{"eligible" => [{:alice}]}
             )
  end

  test "unsupported negation is reported and source program is not mutated" do
    program =
      Program.new()
      |> Program.add_relation("p", [:atom])
      |> Program.add_relation("q", [:atom])
      |> Program.add_rule({"q", [:X]}, [{:negative, {"p", [:X]}}])

    assert %{status: :unsupported} = AbductionSpike.abduce(program, {"q", {:alice}})
    assert program.facts == []
  end

  test "cycle without a base case cannot justify itself" do
    program =
      Program.new()
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_rule(
        {"path", [:X, :Y]},
        [{:positive, {"path", [:X, :Y]}}]
      )

    result =
      AbductionSpike.abduce(program, {"path", {:a, :b}}, abducibles: %{"path" => [{:a, :b}]})

    assert result.status == :error
    assert result.stats.reason == :derived_abducible

    reachable =
      Program.new()
      |> Program.add_relation("edge", [:atom, :atom])
      |> Program.add_relation("path", [:atom, :atom])
      |> Program.add_rule({"path", [:X, :Y]}, [{:positive, {"edge", [:X, :Y]}}])
      |> Program.add_rule(
        {"path", [:X, :Z]},
        [{:positive, {"edge", [:X, :Y]}}, {:positive, {"path", [:Y, :Z]}}]
      )

    impossible =
      AbductionSpike.abduce(reachable, {"path", {:a, :b}}, abducibles: %{})

    assert impossible.status == :impossible
  end

  test "a wrongly typed candidate is rejected before search" do
    program = AbductionSpike.eligibility_program()

    assert %{status: :error, stats: %{reason: :candidate_type_mismatch}} =
             AbductionSpike.abduce(program, {"eligible", {:alice}},
               abducibles: %{"residency_verified" => [{"alice"}]}
             )
  end

  test "hypotheses verify by forward materialization and stay subset-minimal" do
    program = AbductionSpike.eligibility_program()

    result =
      AbductionSpike.abduce(program, {"eligible", {:alice}},
        abducibles: AbductionSpike.eligibility_abducibles()
      )

    Enum.each(result.hypotheses, fn hypothesis ->
      overlay =
        Enum.reduce(hypothesis, program, fn {rel, tuple}, acc ->
          Program.add_fact(acc, rel, Tuple.to_list(tuple))
        end)

      {:ok, knowledge} = ExDatalog.materialize(overlay)
      assert {:alice} in ExDatalog.Knowledge.get(knowledge, "eligible")

      Enum.each(hypothesis, fn fact ->
        smaller = MapSet.delete(hypothesis, fact)

        reduced =
          Enum.reduce(smaller, program, fn {rel, tuple}, acc ->
            Program.add_fact(acc, rel, Tuple.to_list(tuple))
          end)

        {:ok, reduced_knowledge} = ExDatalog.materialize(reduced)
        refute {:alice} in ExDatalog.Knowledge.get(reduced_knowledge, "eligible")
      end)
    end)
  end
end
