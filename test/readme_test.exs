defmodule ExDatalog.ReadmeTest do
  use ExUnit.Case, async: true

  @readme Path.expand("../README.md", __DIR__)
  @external_resource @readme

  test "the schema example finds Alice's descendants" do
    assert run_example("AncestorRules") == [:bob, :carol, :dave]
  end

  test "the aggregate example counts employees by department" do
    assert run_example("DeptStats") == MapSet.new([{:eng, 2}, {:sales, 1}])
  end

  test "the callback example selects the adult user" do
    assert run_example("Gated") == MapSet.new([{:alice}])
  end

  defp run_example(name) do
    pattern = ~r/```elixir\R(defmodule #{name} do\R.*?)\R```/s
    [_, code] = Regex.run(pattern, File.read!(@readme))
    {result, _binding} = Code.eval_string(code, [], file: @readme)
    result
  end
end
