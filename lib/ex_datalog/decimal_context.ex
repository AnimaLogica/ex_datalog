defmodule ExDatalog.DecimalContext do
  @moduledoc false

  @default_precision 28
  @default_rounding :half_even

  @spec with_context(keyword(), (-> result)) :: result when result: term()
  def with_context(opts, fun) when is_function(fun, 0) do
    previous = Decimal.Context.get()
    Decimal.Context.set(context_from_opts(opts))

    try do
      fun.()
    after
      Decimal.Context.set(previous)
    end
  end

  @spec context_from_opts(keyword()) :: Decimal.Context.t()
  def context_from_opts(opts) do
    %Decimal.Context{
      precision: Keyword.get(opts, :decimal_precision, @default_precision),
      rounding: Keyword.get(opts, :decimal_rounding, @default_rounding)
    }
  end
end
