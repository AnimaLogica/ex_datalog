defmodule ExDatalog.Options do
  @moduledoc false

  @known [
    :engine,
    :storage,
    :storage_opts,
    :max_iterations,
    :timeout_ms,
    :strategy,
    :goal,
    :explain,
    :on_incomplete,
    :callback_error,
    :callback_timeout_ms,
    :decimal_precision,
    :decimal_rounding
  ]

  @roundings [:down, :half_up, :half_even, :ceiling, :floor, :half_down, :up]

  @spec validate(keyword()) :: :ok | {:error, ExDatalog.EvaluationError.t()}
  def validate(opts) when is_list(opts) do
    unknown = Keyword.keys(opts) -- @known

    if unknown != [] do
      {:error,
       %ExDatalog.EvaluationError{
         reason: :invalid_option,
         detail: {:unknown_options, unknown}
       }}
    else
      validate_values(opts)
    end
  end

  def validate(_opts) do
    {:error,
     %ExDatalog.EvaluationError{
       reason: :invalid_option,
       detail: :options_must_be_a_keyword_list
     }}
  end

  defp validate_values(opts) do
    checks = [
      {:on_incomplete, Keyword.get(opts, :on_incomplete, :error), &(&1 in [:error, :partial])},
      {:callback_error, Keyword.get(opts, :callback_error, :error), &(&1 in [:error, :filter])},
      {:timeout_ms, Keyword.get(opts, :timeout_ms, 30_000), &positive_integer?/1},
      {:callback_timeout_ms, Keyword.get(opts, :callback_timeout_ms, 100), &positive_integer?/1},
      {:max_iterations, Keyword.get(opts, :max_iterations, 10_000), &positive_integer?/1},
      {:strategy, Keyword.get(opts, :strategy, :semi_naive), &(&1 in [:semi_naive, :magic_sets])},
      {:decimal_precision, Keyword.get(opts, :decimal_precision, 28), &positive_integer?/1},
      {:decimal_rounding, Keyword.get(opts, :decimal_rounding, :half_even), &(&1 in @roundings)},
      {:goal, Keyword.get(opts, :goal, nil), &valid_goal?/1},
      {:explain, Keyword.get(opts, :explain, false), &is_boolean/1}
    ]

    Enum.find_value(checks, :ok, fn {key, value, pred} ->
      if pred.(value) do
        nil
      else
        {:error,
         %ExDatalog.EvaluationError{
           reason: :invalid_option,
           detail: {:invalid_option, key, value}
         }}
      end
    end)
  end

  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp valid_goal?(nil), do: true

  defp valid_goal?({relation, pattern}) when is_binary(relation) and is_list(pattern), do: true
  defp valid_goal?(_), do: false
end
