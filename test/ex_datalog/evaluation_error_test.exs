defmodule ExDatalog.EvaluationErrorTest do
  use ExUnit.Case, async: true
  alias ExDatalog.EvaluationError

  test "a bare EvaluationError message names the reason" do
    bare = %EvaluationError{reason: :timeout}
    assert Exception.message(bare) == "evaluation failed: timeout"
  end

  test "a detailed EvaluationError message includes stratum and detail" do
    detailed = %EvaluationError{reason: :iteration_limit, stratum: 2, detail: :budget}
    assert Exception.message(detailed) =~ "in stratum 2"
    assert Exception.message(detailed) =~ ":budget"
  end
end
