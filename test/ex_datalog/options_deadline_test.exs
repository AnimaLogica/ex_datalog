defmodule ExDatalog.OptionsDeadlineTest do
  use ExUnit.Case, async: true
  alias ExDatalog.Engine.Deadline
  alias ExDatalog.{EvaluationError, Options, Program}

  test "an unknown relation type is a validation error" do
    invalid = %Program{
      relations: %{"n" => %{arity: 1, types: [:banana]}},
      facts: [],
      rules: []
    }

    assert {:error, errors} = ExDatalog.validate(invalid)
    assert Enum.any?(errors, &(&1.kind == :invalid_type))
  end

  test "options must be a keyword list" do
    assert {:error, %EvaluationError{detail: :options_must_be_a_keyword_list}} =
             Options.validate(%{})
  end

  test "an unknown materialize option names the option" do
    assert {:error,
            %EvaluationError{reason: :invalid_option, detail: {:unknown_options, [:bogus]}}} =
             ExDatalog.materialize(Program.new(), timeout_ms: 10, bogus: true)
  end

  test "pipe-friendly validate, compile, and materialize pass through errors" do
    assert {:error, :nope} = ExDatalog.validate({:error, :nope})
    assert {:error, :nope} = ExDatalog.compile({:error, :nope})
    assert {:error, :nope} = ExDatalog.materialize({:error, :nope}, [])
  end

  test "program builders pass through prior errors" do
    assert {:error, "bad"} = Program.add_relation({:error, "bad"}, "n", [:integer])
    assert {:error, "bad"} = Program.add_internal_relation({:error, "bad"}, "__q", [:any])
    assert {:error, "bad"} = Program.add_fact({:error, "bad"}, {"n", [1]})
    assert {:error, "bad"} = Program.add_facts({:error, "bad"}, [])
  end

  test "an expired deadline throws eval_timeout" do
    Deadline.put(System.monotonic_time(:millisecond) - 1)
    assert catch_throw(Deadline.check!()) == {:eval_timeout}
    Deadline.clear()
    assert Deadline.check!() == :ok
  end
end
