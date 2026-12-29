defmodule ExDatalog.Engine.Deadline do
  @moduledoc false

  @key :ex_datalog_deadline

  @spec put(integer()) :: :ok
  def put(deadline_ms) when is_integer(deadline_ms) do
    Process.put(@key, deadline_ms)
    :ok
  end

  @spec clear() :: :ok
  def clear do
    Process.delete(@key)
    :ok
  end

  @spec check!() :: :ok
  def check! do
    case Process.get(@key) do
      nil ->
        :ok

      deadline_ms ->
        if System.monotonic_time(:millisecond) > deadline_ms do
          throw({:eval_timeout})
        else
          :ok
        end
    end
  end

  @spec remaining_ms() :: non_neg_integer() | nil
  def remaining_ms do
    case Process.get(@key) do
      nil ->
        nil

      deadline_ms ->
        max(deadline_ms - System.monotonic_time(:millisecond), 0)
    end
  end
end
