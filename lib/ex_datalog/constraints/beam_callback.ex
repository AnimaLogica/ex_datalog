defmodule ExDatalog.Constraints.BeamCallback do
  @moduledoc """
  Evaluation of BEAM callback predicates.

  A callback applies an Elixir function to argument values resolved (by variable
  name) from the current binding. The function must be deterministic and
  side-effect free — these are caller contracts, not enforced.

  The engine enforces only:

  - **Timeout** — the call runs in a `spawn_monitor`-ed process with a
    configurable timeout (`:callback_timeout_ms`, default 100ms). A timeout
    is an error by default. Late result messages are flushed from the mailbox.
  - **Exception isolation** — a raised exception is an error by default.

  Boolean callbacks (`result: nil`) act as filters: `true` keeps the binding
  and `false` drops it. A raise, timeout, or invalid return is an error
  unless `callback_error: :filter` is set. That legacy policy is unsafe for
  negative authorization, because a failed callback looks the same as a
  false one. Value-returning callbacks (`result: {:var, name}`) bind the
  return value to `name`, or check equality when `name` is already bound.
  """

  alias ExDatalog.Engine.Deadline
  alias ExDatalog.EvaluationError
  alias ExDatalog.IR
  alias ExDatalog.Value

  @default_timeout_ms 100

  @doc """
  Applies a callback against a binding.

  Returns `{:ok, binding}` (boolean true, or value bound), `:filter`
  (boolean false or unbound argument), or `{:error, error}` when the
  callback times out, raises, or returns an invalid result. Pass
  `callback_error: :filter` to turn those failures into `:filter`.
  """
  @spec apply_callback(IR.Callback.t(), map(), keyword()) ::
          {:ok, map()} | :filter | {:error, ExDatalog.EvaluationError.t()}
  def apply_callback(
        %IR.Callback{module: m, function: f, args: arg_terms, result: result} = callback,
        binding,
        opts
      ) do
    case resolve_args(arg_terms, binding) do
      {:ok, args} ->
        case check_arg_types(callback, args) do
          :ok ->
            apply_resolved(m, f, args, result, binding, opts)

          {:error, error} ->
            {:error, error}
        end

      :unbound ->
        :filter
    end
  end

  defp apply_resolved(m, f, args, result, binding, opts) do
    timeout = callback_wait_ms(opts)

    case safe_apply(m, f, args, timeout) do
      {:ok, true} when result == nil ->
        {:ok, binding}

      {:ok, false} when result == nil ->
        :filter

      {:ok, value} when result != nil ->
        bind_result(binding, result, value, opts)

      {:ok, other} ->
        callback_failure(opts, :callback_result, other)

      {:error, :timeout} ->
        if overall_timeout_expired?() do
          throw({:eval_timeout})
        else
          callback_failure(opts, :callback_timeout, {m, f})
        end

      {:error, reason} ->
        callback_failure(opts, :callback_exception, reason)
    end
  end

  defp callback_wait_ms(opts) do
    configured = Keyword.get(opts, :callback_timeout_ms, @default_timeout_ms)

    case Deadline.remaining_ms() do
      nil -> configured
      0 -> throw({:eval_timeout})
      left -> min(configured, left)
    end
  end

  defp overall_timeout_expired? do
    case Deadline.remaining_ms() do
      0 -> true
      _ -> false
    end
  end

  defp check_arg_types(%IR.Callback{arg_types: nil}, _args), do: :ok

  defp check_arg_types(%IR.Callback{arg_types: types, module: m, function: f}, args)
       when is_list(types) do
    mismatch =
      args
      |> Enum.zip(types)
      |> Enum.with_index()
      |> Enum.find(fn {{value, type}, _idx} -> not Value.matches_type?(value, type) end)

    case mismatch do
      nil ->
        :ok

      {{value, type}, idx} ->
        {:error,
         %EvaluationError{
           reason: :type_mismatch,
           detail: %{
             callback: {m, f},
             argument: idx,
             expected: type,
             actual: Value.type_of(value)
           }
         }}
    end
  end

  defp resolve_args(arg_terms, binding) do
    Enum.reduce_while(arg_terms, {:ok, []}, fn term, {:ok, acc} ->
      case IR.resolve_operand(term, binding) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :unbound -> {:halt, :unbound}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      :unbound -> :unbound
    end
  end

  defp bind_result(binding, {:var, name}, value, opts) do
    if Value.supported_ground?(value) do
      put_canonical(binding, name, Value.canonical(value))
    else
      callback_failure(opts, :callback_result, value)
    end
  end

  defp put_canonical(binding, name, canonical) do
    case Map.fetch(binding, name) do
      {:ok, bound} ->
        if Value.equal?(bound, canonical), do: {:ok, binding}, else: :filter

      :error ->
        {:ok, Map.put(binding, name, canonical)}
    end
  end

  defp callback_failure(opts, reason, detail) do
    case Keyword.get(opts, :callback_error, :error) do
      :filter ->
        :filter

      :error ->
        {:error,
         %EvaluationError{
           reason: reason,
           detail: detail
         }}

      other ->
        {:error,
         %EvaluationError{
           reason: :callback_result,
           detail: {:invalid_callback_error, other}
         }}
    end
  end

  defp flush_late(ref) do
    receive do
      {^ref, _} -> flush_late(ref)
    after
      0 -> :ok
    end
  end

  # Run the callback in an unlinked, monitored process so that a raise or
  # exit inside the callback does not propagate to (or kill) the evaluator.
  # A crash or timeout is reported as `{:error, _}` and becomes an evaluation
  # error unless `callback_error: :filter` is set.
  defp safe_apply(module, function, args, timeout_ms) do
    parent = self()
    ref = make_ref()
    decimal_context = Decimal.Context.get()

    {pid, monitor_ref} =
      spawn_monitor(fn ->
        Decimal.Context.set(decimal_context)

        result =
          try do
            {:ok, apply(module, function, args)}
          rescue
            e -> {:error, e}
          catch
            kind, reason -> {:error, {kind, reason}}
          end

        send(parent, {ref, result})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(monitor_ref, [:flush])
        result

      {:DOWN, ^monitor_ref, :process, ^pid, reason} ->
        {:error, reason}
    after
      timeout_ms ->
        # The worker may have finished while this process was scheduled out.
        # Prefer a completed result or crash over a false timeout.
        receive do
          {^ref, result} ->
            Process.demonitor(monitor_ref, [:flush])
            result

          {:DOWN, ^monitor_ref, :process, ^pid, reason} ->
            {:error, reason}
        after
          0 ->
            Process.exit(pid, :kill)
            Process.demonitor(monitor_ref, [:flush])
            flush_late(ref)
            {:error, :timeout}
        end
    end
  end
end
