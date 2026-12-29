defmodule ExDatalog.Query do
  @moduledoc """
  A parameterized conjunctive query.

  A query is an explicit value: parameter names and types, projected
  variables, and a body. `ExDatalog.query/4` lowers it to a synthetic
  predicate and evaluates that predicate with the existing engine.

  Parameter maps may use string or atom keys. Atom keys are converted with
  `Atom.to_string/1`; query input never creates atoms. Results are an
  unordered set of tuples in projection order. Repeated projected variables
  repeat the same value. Zero-column queries are rejected.

  Aggregates are not allowed in a query body. Query a materialized aggregate
  relation instead.
  """

  alias ExDatalog.{Atom, Constraint, Rule, Term}

  @enforce_keys [:find, :body]
  defstruct [:name, :find, :body, params: [], constraints: []]

  @typedoc "A declared parameter name and its value type."
  @type param :: {String.t(), ExDatalog.Value.type_name()}

  @typedoc """
  A query value.

  - `name` — optional query name, for example `:descendants`
  - `params` — declared parameters, for example `[{"who", :atom}]`
  - `find` — projected variable names, for example `["Y"]`
  - `body` — positive, negative, and callback literals
  - `constraints` — comparison and arithmetic constraints
  """
  @type t :: %__MODULE__{
          name: atom() | nil,
          params: [param()],
          find: [String.t()],
          body: [Rule.literal()],
          constraints: [Constraint.t()]
        }

  @synthetic "__query"

  @doc """
  Returns the synthetic relation used to evaluate a query.

  ## Examples

      iex> ExDatalog.Query.synthetic_relation()
      "__query"
  """
  @spec synthetic_relation() :: String.t()
  def synthetic_relation, do: @synthetic

  @doc """
  Builds a query from `params`, `find`, `body`, and optional `constraints`.

  ## Examples

      iex> alias ExDatalog.{Atom, Query, Term}
      iex> query =
      ...>   Query.new(
      ...>     params: [{"who", :atom}],
      ...>     find: ["Y"],
      ...>     body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      ...>   )
      iex> query.find
      ["Y"]
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    query = %__MODULE__{
      name: Keyword.get(opts, :name),
      params: normalize_declared_params(Keyword.get(opts, :params, [])),
      find: Keyword.fetch!(opts, :find),
      body: Keyword.fetch!(opts, :body),
      constraints: Keyword.get(opts, :constraints, [])
    }

    query
  end

  @doc """
  Checks query shape, parameter declarations, and projection safety.

  ## Examples

      iex> alias ExDatalog.{Atom, Query, Term}
      iex> query =
      ...>   Query.new(
      ...>     find: ["Y"],
      ...>     body: [{:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])}]
      ...>   )
      iex> Query.validate(query)
      :ok
  """
  @spec validate(t()) :: :ok | {:error, ExDatalog.EvaluationError.t()}
  def validate(%__MODULE__{} = query) do
    names = Enum.map(query.params, &elem(&1, 0))
    unknown_types = unknown_parameter_types(query)

    cond do
      query.find == [] ->
        {:error, error(:zero_column_query)}

      names != Enum.uniq(names) ->
        {:error, error(:duplicate_parameter)}

      unknown_types != [] ->
        {:error, error({:unknown_parameter_type, unknown_types})}

      Enum.any?(query.constraints, &Constraint.aggregate_op?(&1.op)) ->
        {:error, error(:aggregate_in_query)}

      missing_find_vars(query) != [] ->
        {:error, error({:unbound_projection, missing_find_vars(query)})}

      unused_params(query) != [] ->
        {:error, error({:unused_parameter, unused_params(query)})}

      undeclared_params(query) != [] ->
        {:error, error({:undeclared_parameter, undeclared_params(query)})}

      true ->
        :ok
    end
  end

  @doc """
  Binds a parameter map and returns the synthetic rule and projection.

  ## Examples

      iex> alias ExDatalog.{Atom, Query, Term}
      iex> query =
      ...>   Query.new(
      ...>     params: [{"who", :atom}],
      ...>     find: ["Y"],
      ...>     body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      ...>   )
      iex> {:ok, _rule, find} = Query.bind(query, %{"who" => :alice})
      iex> find
      ["Y"]
  """
  @spec bind(t(), map()) ::
          {:ok, Rule.t(), [String.t()]} | {:error, ExDatalog.EvaluationError.t()}
  def bind(%__MODULE__{} = query, params) when is_map(params) do
    with :ok <- validate(query),
         {:ok, normalized} <- normalize_param_map(params),
         :ok <- check_param_keys(query, normalized),
         :ok <- check_param_types(query, normalized) do
      constraints = Enum.map(query.constraints, &bind_constraint(&1, normalized))
      body = Enum.map(query.body, &bind_literal(&1, normalized))
      head_terms = Enum.map(query.find, &Term.var/1)
      rule = Rule.new(Atom.new(@synthetic, head_terms), body, constraints)
      {:ok, rule, query.find}
    end
  end

  defp normalize_declared_params(params) do
    Enum.map(params, fn
      {name, type} when is_atom(name) -> {Kernel.to_string(name), type}
      {name, type} when is_binary(name) -> {name, type}
      name when is_atom(name) -> {Kernel.to_string(name), :any}
      name when is_binary(name) -> {name, :any}
    end)
  end

  defp normalize_param_map(params) do
    Enum.reduce_while(params, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      name =
        cond do
          is_binary(key) -> key
          is_atom(key) -> Kernel.to_string(key)
          true -> nil
        end

      cond do
        is_nil(name) ->
          {:halt, {:error, error(:invalid_parameter_key, :invalid_parameters)}}

        Map.has_key?(acc, name) ->
          {:halt, {:error, error({:duplicate_parameter, name}, :invalid_parameters)}}

        true ->
          {:cont, {:ok, Map.put(acc, name, value)}}
      end
    end)
  end

  defp check_param_keys(query, params) do
    expected = MapSet.new(Enum.map(query.params, &elem(&1, 0)))
    given = MapSet.new(Map.keys(params))

    if expected == given do
      :ok
    else
      {:error,
       error(
         {:parameter_mismatch, MapSet.to_list(expected), MapSet.to_list(given)},
         :invalid_parameters
       )}
    end
  end

  defp check_param_types(query, params) do
    Enum.reduce_while(query.params, :ok, fn {name, type}, :ok ->
      value = Map.fetch!(params, name)

      if ExDatalog.Value.matches_type?(value, type) do
        {:cont, :ok}
      else
        {:halt, {:error, error({:parameter_type, name, type}, :invalid_parameters)}}
      end
    end)
  end

  defp bind_literal({polarity, %Atom{relation: rel, terms: terms}}, params) do
    {polarity, Atom.new(rel, Enum.map(terms, &bind_term(&1, params)))}
  end

  defp bind_literal({:callback, callback}, params) do
    args = Enum.map(callback.args, &bind_term(&1, params))
    result = bind_term(callback.result, params)
    {:callback, %{callback | args: args, result: result}}
  end

  defp bind_literal(other, _params), do: other

  defp bind_constraint(%Constraint{} = c, params) do
    %{
      c
      | left: bind_term(c.left, params),
        right: bind_term(c.right, params),
        result: bind_term(c.result, params)
    }
  end

  defp bind_term({:param, name}, params),
    do: Term.const(ExDatalog.Value.canonical(Map.fetch!(params, name)))

  defp bind_term(term, _params), do: term

  defp missing_find_vars(query) do
    bound = bound_vars(query)
    Enum.reject(query.find, &MapSet.member?(bound, &1))
  end

  defp unused_params(query) do
    used = used_params(query)
    query.params |> Enum.map(&elem(&1, 0)) |> Enum.reject(&MapSet.member?(used, &1))
  end

  defp undeclared_params(query) do
    declared = MapSet.new(Enum.map(query.params, &elem(&1, 0)))
    query |> used_params() |> MapSet.difference(declared) |> MapSet.to_list()
  end

  defp bound_vars(query) do
    body_vars =
      Enum.flat_map(query.body, fn
        {:positive, %Atom{terms: terms}} -> var_names(terms)
        {:callback, callback} -> var_names(callback.args ++ [callback.result])
        _ -> []
      end)

    constraint_vars =
      Enum.flat_map(query.constraints, fn %Constraint{result: result} -> var_names([result]) end)

    MapSet.new(body_vars ++ constraint_vars)
  end

  defp used_params(query) do
    body_params =
      Enum.flat_map(query.body, fn
        {_, %Atom{terms: terms}} -> param_names(terms)
        {:callback, callback} -> param_names(callback.args ++ [callback.result])
        _ -> []
      end)

    constraint_params =
      Enum.flat_map(query.constraints, fn %Constraint{} = c ->
        param_names([c.left, c.right, c.result])
      end)

    MapSet.new(body_params ++ constraint_params)
  end

  defp var_names(terms) do
    Enum.flat_map(terms, fn
      {:var, name} -> [name]
      _ -> []
    end)
  end

  defp param_names(terms) do
    Enum.flat_map(terms, fn
      {:param, name} -> [name]
      _ -> []
    end)
  end

  defp unknown_parameter_types(query) do
    query.params
    |> Enum.reject(fn {_name, type} -> ExDatalog.Value.valid_type?(type) end)
    |> Enum.map(fn {name, type} -> {name, type} end)
  end

  defp error(detail, reason \\ :invalid_query) do
    %ExDatalog.EvaluationError{reason: reason, detail: detail}
  end
end
