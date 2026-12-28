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

  @spec validate(keyword()) :: :ok | {:error, ExDatalog.EvaluationError.t()}
  def validate(opts) when is_list(opts) do
    unknown = Keyword.keys(opts) -- @known

    cond do
      unknown != [] ->
        {:error,
         %ExDatalog.EvaluationError{
           reason: :invalid_option,
           detail: {:unknown_options, unknown}
         }}

      Keyword.get(opts, :on_incomplete, :error) not in [:error, :partial] ->
        {:error,
         %ExDatalog.EvaluationError{
           reason: :invalid_option,
           detail: {:invalid_option, :on_incomplete, Keyword.get(opts, :on_incomplete)}
         }}

      Keyword.get(opts, :callback_error, :error) not in [:error, :filter] ->
        {:error,
         %ExDatalog.EvaluationError{
           reason: :invalid_option,
           detail: {:invalid_option, :callback_error, Keyword.get(opts, :callback_error)}
         }}

      true ->
        :ok
    end
  end

  def validate(_opts) do
    {:error,
     %ExDatalog.EvaluationError{
       reason: :invalid_option,
       detail: :options_must_be_a_keyword_list
     }}
  end
end
