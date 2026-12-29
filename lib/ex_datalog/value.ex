defmodule ExDatalog.Value do
  @moduledoc """
  Canonical term contract for ExDatalog values.

  Validation, IR conversion, joins, constraints, and provenance all go
  through this module so identity stays the same on every path.

  Supported ground values are integers, strings, atoms, Decimals, and lists
  of those values. Declared column types are `:integer`, `:string`, `:atom`,
  `:decimal`, and `:any`. `:any` accepts any supported ground value except
  that facts still reject lists.

  Identity is type-sensitive: integer `1`, float `1.0`, and Decimal `1` are
  distinct. Decimal `1.0` and `1.00` are the same fact. Canonical Decimal
  form has an exponent of at most 0, no trailing fractional zeros, and a
  positive zero. `Decimal.normalize/1` is not used.

  NaN and infinity are rejected. A Decimal with more than #{1000} digits, or
  an exponent whose absolute value is greater than #{1000}, is rejected so a
  value such as `1E+1000000000` cannot exhaust memory.
  """

  @types [:integer, :string, :atom, :decimal, :any]
  @max_digits 1000
  @max_exp 1000

  @typedoc "Declared column type. Example: `:decimal`."
  @type type_name :: :integer | :string | :atom | :decimal | :any
  @typedoc "Native ground value. Example: `Decimal.new(\"1.0\")`."
  @type native :: integer() | String.t() | atom() | Decimal.t() | [native()]
  @typedoc "IR encoding of a native value. Example: `{:decimal, Decimal.new(\"1\")}`."
  @type ir_value ::
          {:int, integer()}
          | {:str, String.t()}
          | {:atom, atom()}
          | {:decimal, Decimal.t()}
          | {:list, [ir_value()]}

  @doc """
  Declared column types accepted in this release.

  ## Examples

      iex> :decimal in ExDatalog.Value.types()
      true
  """
  @spec types() :: [:any | :atom | :decimal | :integer | :string, ...]
  def types, do: @types

  @doc """
  Returns true when `type` is a declared column type.

  ## Examples

      iex> ExDatalog.Value.valid_type?(:decimal)
      true

      iex> ExDatalog.Value.valid_type?(:float)
      false
  """
  @spec valid_type?(term()) :: boolean()
  def valid_type?(type), do: type in @types

  @doc """
  Returns true when `value` is a supported ground term.

  ## Examples

      iex> ExDatalog.Value.supported_ground?(Decimal.new("1.0"))
      true

      iex> ExDatalog.Value.supported_ground?(1.0)
      false

      iex> ExDatalog.Value.supported_ground?(Decimal.new("NaN"))
      false
  """
  @spec supported_ground?(term()) :: boolean()
  def supported_ground?(value) when is_integer(value) or is_binary(value) or is_atom(value),
    do: true

  def supported_ground?(%Decimal{} = value), do: match?({:ok, _}, canonical_decimal(value))
  def supported_ground?(value) when is_list(value), do: Enum.all?(value, &supported_ground?/1)
  def supported_ground?(_), do: false

  @doc """
  Returns true when `value` belongs to the declared column type.

  ## Examples

      iex> ExDatalog.Value.matches_type?(1, :integer)
      true

      iex> ExDatalog.Value.matches_type?("1", :integer)
      false
  """
  @spec matches_type?(term(), type_name()) :: boolean()
  def matches_type?(value, :any), do: supported_ground?(value) and not is_list(value)
  def matches_type?(value, :integer), do: is_integer(value)
  def matches_type?(value, :string), do: is_binary(value)
  def matches_type?(value, :atom), do: is_atom(value)
  def matches_type?(%Decimal{} = value, :decimal), do: supported_ground?(value)
  def matches_type?(_, _), do: false

  @doc """
  Returns the runtime type name of a value.

  ## Examples

      iex> ExDatalog.Value.type_of(Decimal.new("1"))
      :decimal

      iex> ExDatalog.Value.type_of(1.0)
      :unsupported
  """
  @spec type_of(term()) :: :atom | :decimal | :integer | :list | :string | :unsupported
  def type_of(value) when is_integer(value), do: :integer
  def type_of(value) when is_binary(value), do: :string
  def type_of(value) when is_atom(value), do: :atom
  def type_of(%Decimal{}), do: :decimal
  def type_of(value) when is_list(value), do: :list
  def type_of(_), do: :unsupported

  @doc """
  Returns the canonical form of a supported value.

  ## Examples

      iex> ExDatalog.Value.canonical(Decimal.new("1.00"))
      Decimal.new("1")

      iex> ExDatalog.Value.canonical(Decimal.new("NaN"))
      ** (ArgumentError) invalid Decimal: :nan
  """
  @spec canonical(native()) :: native()
  def canonical(%Decimal{} = value) do
    case canonical_decimal(value) do
      {:ok, canonical} -> canonical
      {:error, reason} -> raise ArgumentError, "invalid Decimal: #{inspect(reason)}"
    end
  end

  def canonical(value) when is_list(value), do: Enum.map(value, &canonical/1)
  def canonical(value), do: value

  @doc """
  Canonicalizes a Decimal, or returns an error for NaN, infinity, or size limits.

  ## Examples

      iex> {:ok, value} = ExDatalog.Value.canonical_decimal(Decimal.new("1.00"))
      iex> value
      Decimal.new("1")

      iex> ExDatalog.Value.canonical_decimal(Decimal.new("NaN"))
      {:error, :nan}

      iex> ExDatalog.Value.canonical_decimal(Decimal.new("Inf"))
      {:error, :infinity}

      iex> ExDatalog.Value.canonical_decimal(:nope)
      {:error, :invalid_decimal}

      iex> ExDatalog.Value.canonical_decimal(%Decimal{sign: 1, coef: 1, exp: 1_000_000_000})
      {:error, {:exponent_limit, 1_000_000_000}}
  """
  @spec canonical_decimal(Decimal.t()) :: {:ok, Decimal.t()} | {:error, term()}
  def canonical_decimal(%Decimal{coef: :NaN}), do: {:error, :nan}
  def canonical_decimal(%Decimal{coef: :inf}), do: {:error, :infinity}

  def canonical_decimal(%Decimal{sign: sign, coef: coef, exp: exp})
      when is_integer(coef) and is_integer(exp) do
    cond do
      abs(exp) > @max_exp ->
        {:error, {:exponent_limit, exp}}

      digit_count(coef) > @max_digits ->
        {:error, {:digit_limit, digit_count(coef)}}

      coef == 0 ->
        {:ok, %Decimal{sign: 1, coef: 0, exp: 0}}

      true ->
        {coef, exp} = strip_fractional_zeros(coef, exp)
        {coef, exp} = expand_positive_exponent(coef, exp)

        if digit_count(coef) > @max_digits do
          {:error, {:digit_limit, digit_count(coef)}}
        else
          {:ok, %Decimal{sign: sign, coef: coef, exp: exp}}
        end
    end
  end

  def canonical_decimal(_), do: {:error, :invalid_decimal}

  @doc """
  Parses a Decimal string and returns its canonical form.

  ## Examples

      iex> {:ok, value} = ExDatalog.Value.parse_decimal("1.00")
      iex> value
      Decimal.new("1")

      iex> ExDatalog.Value.parse_decimal("nope")
      {:error, {:invalid_decimal, "nope"}}
  """
  @spec parse_decimal(String.t()) :: {:ok, Decimal.t()} | {:error, term()}
  def parse_decimal(string) when is_binary(string) do
    case Decimal.parse(string) do
      {decimal, ""} -> canonical_decimal(decimal)
      _ -> {:error, {:invalid_decimal, string}}
    end
  end

  @doc """
  Converts an integer to a canonical Decimal.

  ## Examples

      iex> ExDatalog.Value.decimal_from_integer(1)
      Decimal.new("1")
  """
  @spec decimal_from_integer(integer()) :: Decimal.t()
  def decimal_from_integer(value) when is_integer(value), do: canonical(Decimal.new(value))

  @doc """
  Parses a Decimal string. Same as `parse_decimal/1`.

  ## Examples

      iex> {:ok, value} = ExDatalog.Value.decimal_from_string("2.50")
      iex> value
      Decimal.new("2.5")

      iex> ExDatalog.Value.decimal_from_string("nope")
      {:error, {:invalid_decimal, "nope"}}
  """
  @spec decimal_from_string(String.t()) :: {:ok, Decimal.t()} | {:error, term()}
  def decimal_from_string(string), do: parse_decimal(string)

  @doc """
  Converts a native value to its IR representation.

  ## Examples

      iex> ExDatalog.Value.to_ir(1)
      {:int, 1}

      iex> ExDatalog.Value.to_ir(1.0)
      ** (ArgumentError) unsupported value: 1.0
  """
  @spec to_ir(native()) :: ir_value()
  def to_ir(value) when is_integer(value), do: {:int, value}
  def to_ir(value) when is_binary(value), do: {:str, value}
  def to_ir(value) when is_atom(value), do: {:atom, value}
  def to_ir(%Decimal{} = value), do: {:decimal, canonical(value)}
  def to_ir(value) when is_list(value), do: {:list, Enum.map(value, &to_ir/1)}

  def to_ir(value) do
    raise ArgumentError, "unsupported value: #{inspect(value)}"
  end

  @doc """
  Converts an IR value back to a native term.

  ## Examples

      iex> ExDatalog.Value.from_ir({:int, 1})
      1

      iex> ExDatalog.Value.from_ir({:decimal, Decimal.new("1")})
      Decimal.new("1")
  """
  @spec from_ir(ir_value()) :: native()
  def from_ir({:int, n}), do: n
  def from_ir({:str, s}), do: s
  def from_ir({:atom, a}), do: a
  def from_ir({:decimal, d}), do: d
  def from_ir({:list, elements}), do: Enum.map(elements, &from_ir/1)

  @doc """
  Type-sensitive equality after canonicalization.

  ## Examples

      iex> ExDatalog.Value.equal?(Decimal.new("1.0"), Decimal.new("1.00"))
      true

      iex> ExDatalog.Value.equal?(1, Decimal.new("1"))
      false
  """
  @spec equal?(term(), term()) :: boolean()
  def equal?(left, right) when left === right, do: true
  def equal?(left, right), do: canonical_safe(left) === canonical_safe(right)

  defp canonical_safe(%Decimal{} = value) do
    case canonical_decimal(value) do
      {:ok, canonical} -> canonical
      {:error, _} -> value
    end
  end

  defp canonical_safe(value) when is_list(value), do: Enum.map(value, &canonical_safe/1)
  defp canonical_safe(value), do: value

  defp strip_fractional_zeros(coef, exp) when exp < 0 and rem(coef, 10) == 0 do
    strip_fractional_zeros(div(coef, 10), exp + 1)
  end

  defp strip_fractional_zeros(coef, exp), do: {coef, exp}

  defp expand_positive_exponent(coef, exp) when exp > 0 do
    {coef * pow10(exp), 0}
  end

  defp expand_positive_exponent(coef, exp), do: {coef, exp}

  defp pow10(0), do: 1
  defp pow10(n) when n > 0, do: 10 * pow10(n - 1)

  defp digit_count(0), do: 1
  defp digit_count(coef), do: coef |> abs() |> Integer.digits() |> length()

  @doc """
  Adds two Decimals without context rounding.

  ## Examples

      iex> ExDatalog.Value.exact_add(Decimal.new("0.1"), Decimal.new("0.2"))
      Decimal.new("0.3")
  """
  @spec exact_add(Decimal.t(), Decimal.t()) :: Decimal.t()
  def exact_add(left, right), do: exact_combine(left, right, &+/2)

  @doc """
  Subtracts two Decimals without context rounding.

  ## Examples

      iex> ExDatalog.Value.exact_sub(Decimal.new("1.0"), Decimal.new("0.4"))
      Decimal.new("0.6")
  """
  @spec exact_sub(Decimal.t(), Decimal.t()) :: Decimal.t()
  def exact_sub(left, right), do: exact_combine(left, right, &-/2)

  @doc """
  Multiplies two Decimals without context rounding.

  ## Examples

      iex> ExDatalog.Value.exact_mul(Decimal.new("1.5"), Decimal.new("2"))
      Decimal.new("3")
  """
  @spec exact_mul(Decimal.t(), Decimal.t()) :: Decimal.t()
  def exact_mul(%Decimal{} = left, %Decimal{} = right) do
    left = canonical(left)
    right = canonical(right)
    sign = if left.sign == right.sign, do: 1, else: -1
    canonical(%Decimal{sign: sign, coef: left.coef * right.coef, exp: left.exp + right.exp})
  end

  defp exact_combine(%Decimal{} = left, %Decimal{} = right, fun) do
    left = canonical(left)
    right = canonical(right)
    exp = min(left.exp, right.exp)
    left_coef = signed_coef(left) * pow10(left.exp - exp)
    right_coef = signed_coef(right) * pow10(right.exp - exp)
    from_signed(fun.(left_coef, right_coef), exp)
  end

  defp signed_coef(%Decimal{sign: 1, coef: coef}), do: coef
  defp signed_coef(%Decimal{sign: -1, coef: coef}), do: -coef

  defp from_signed(0, _exp), do: %Decimal{sign: 1, coef: 0, exp: 0}

  defp from_signed(coef, exp) when coef < 0 do
    canonical(%Decimal{sign: -1, coef: -coef, exp: exp})
  end

  defp from_signed(coef, exp) do
    canonical(%Decimal{sign: 1, coef: coef, exp: exp})
  end
end
