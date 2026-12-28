defmodule ExDatalog.EvaluationError do
  @moduledoc """
  Structured error for an evaluation that did not finish, or for a callback
  that failed.

  `reason` is `:timeout`, `:iteration_limit`, `:callback_timeout`,
  `:callback_exception`, `:callback_result`, or `:invalid_option`.
  """

  @enforce_keys [:reason]
  defexception [:reason, :stratum, :iterations, :elapsed_ms, :detail]

  @type reason ::
          :timeout
          | :iteration_limit
          | :callback_timeout
          | :callback_exception
          | :callback_result
          | :invalid_option

  @type t :: %__MODULE__{
          reason: reason(),
          stratum: non_neg_integer() | nil,
          iterations: non_neg_integer() | nil,
          elapsed_ms: non_neg_integer() | nil,
          detail: term()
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
