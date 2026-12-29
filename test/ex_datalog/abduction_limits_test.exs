defmodule ExDatalog.AbductionLimitsTest do
  use ExUnit.Case, async: true
  alias ExDatalog.{Atom, Callback, Program, Rule, Term}

  defmodule Callbacks do
    def same(x), do: x
  end

  test "a zero candidate budget reports incomplete" do
    program = ExDatalog.AbductionSpike.eligibility_program()

    assert %{status: :incomplete, stats: %{reason: :max_candidates}} =
             ExDatalog.AbductionSpike.abduce(program, {"eligible", {:alice}},
               abducibles: ExDatalog.AbductionSpike.eligibility_abducibles(),
               max_candidates: 0
             )
  end

  test "next_question of an empty hypothesis list is nil" do
    assert ExDatalog.AbductionSpike.next_question([]) == nil
  end

  test "a callback rule is outside the abduction fragment" do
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
end
