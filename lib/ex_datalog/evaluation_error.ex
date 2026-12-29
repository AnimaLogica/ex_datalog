defmodule ExDatalog.EvaluationError do
  @moduledoc """
  Structured error for an evaluation that did not finish, or for a callback
  that failed.

  `reason` is `:timeout`, `:iteration_limit`, `:callback_timeout`,
  `:callback_exception`, `:callback_result`, `:invalid_option`,
  `:invalid_parameters`, `:invalid_query`, `:incomplete_snapshot`,
  `:type_mismatch`, `:arithmetic_limit`, or `:invalid_aggregate_input`.

  `:invalid_option` is reserved for bad materialization or query options.
  Query construction failures use `:invalid_query`. Parameter maps that do
  not match the declared query use `:invalid_parameters`. A snapshot that
  is incomplete or goal-scoped uses `:incomplete_snapshot`.

  An error raised while a rule runs also carries `stratum`, `rule_id` (the
  compiled rule id), `elapsed_ms`, and `iterations`, the number of iterations
  that finished before it, over all strata. A timeout or iteration limit has
  no `rule_id`.
  """

  @enforce_keys [:reason]
  defexception [:reason, :stratum, :iterations, :elapsed_ms, :detail, :rule_id]

  @typedoc "Evaluation failure reason. Example: `:timeout`."
  @type reason ::
          :timeout
          | :iteration_limit
          | :callback_timeout
          | :callback_exception
          | :callback_result
          | :invalid_option
          | :invalid_parameters
          | :invalid_query
          | :incomplete_snapshot
          | :type_mismatch
          | :arithmetic_limit
          | :invalid_aggregate_input

  @typedoc """
  Structured evaluation error.

  Example: `%ExDatalog.EvaluationError{reason: :timeout, stratum: 0, iterations: 3, elapsed_ms: 12, detail: nil}`.
  """
  @type t :: %__MODULE__{
          reason: reason(),
          stratum: non_neg_integer() | nil,
          iterations: non_neg_integer() | nil,
          elapsed_ms: non_neg_integer() | nil,
          detail: term(),
          rule_id: non_neg_integer() | nil
        }

  @impl true
  def message(%__MODULE__{} = error) do
    "evaluation failed: #{error.reason}" <>
      stratum_text(error.stratum) <>
      detail_text(error.detail)
  end

  defp stratum_text(nil), do: ""
  defp stratum_text(stratum), do: " in stratum #{stratum}"

  defp detail_text(nil), do: ""
  defp detail_text(detail), do: " (#{inspect(detail)})"
end
