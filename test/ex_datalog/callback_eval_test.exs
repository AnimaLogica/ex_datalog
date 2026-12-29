defmodule ExDatalog.CallbackEvalTest do
  use ExUnit.Case, async: true
  alias ExDatalog.Constraints.BeamCallback
  alias ExDatalog.EvaluationError
  alias ExDatalog.IR.Callback, as: IRCallback

  defmodule Callbacks do
    def same(x), do: x
    def not_boolean(_x), do: :maybe
    def boom(x), do: throw({:callback_throw, x})
  end

  defp bool_cb do
    %IRCallback{module: Callbacks, function: :not_boolean, args: [{:var, "X"}], result: nil}
  end

  defp value_cb do
    %IRCallback{
      module: Callbacks,
      function: :same,
      args: [{:var, "X"}],
      result: {:var, "Y"}
    }
  end

  test "an unbound callback argument filters the binding" do
    assert :filter = BeamCallback.apply_callback(bool_cb(), %{}, [])
  end

  test "a non-boolean callback result is a callback_result error" do
    assert {:error, %EvaluationError{reason: :callback_result}} =
             BeamCallback.apply_callback(bool_cb(), %{"X" => 1}, [])
  end

  test "a bound callback output that matches keeps the binding" do
    assert {:ok, %{"X" => 1, "Y" => 1}} =
             BeamCallback.apply_callback(value_cb(), %{"X" => 1, "Y" => 1}, [])
  end

  test "a bound callback output that disagrees filters the binding" do
    assert :filter = BeamCallback.apply_callback(value_cb(), %{"X" => 1, "Y" => 2}, [])
  end

  test "a throwing callback is a callback_exception error" do
    thrower = %IRCallback{
      module: Callbacks,
      function: :boom,
      args: [{:var, "X"}],
      result: nil
    }

    assert {:error, %EvaluationError{reason: :callback_exception}} =
             BeamCallback.apply_callback(thrower, %{"X" => 1}, [])
  end

  test "an unknown callback_error option is rejected" do
    assert {:error, %EvaluationError{detail: {:invalid_callback_error, :nope}}} =
             BeamCallback.apply_callback(bool_cb(), %{"X" => 1}, callback_error: :nope)
  end
end
