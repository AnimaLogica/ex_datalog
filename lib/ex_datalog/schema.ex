defmodule ExDatalog.UnsupportedFeature do
  @moduledoc """
  Returned when a DSL feature is recognized but not yet implemented.

  The `feature` field names the unsupported feature.
  The `planned_for` field indicates the target release.

  ## Examples

      iex> uf = %ExDatalog.UnsupportedFeature{feature: :aggregates, planned_for: "v0.6.0"}
      iex> uf.feature
      :aggregates
      iex> uf.planned_for
      "v0.6.0"
  """

  @enforce_keys [:feature, :planned_for]
  defstruct [:feature, :planned_for]

  @type t :: %__MODULE__{feature: atom(), planned_for: String.t()}
end

defmodule ExDatalog.Schema do
  @moduledoc """
  An Ecto-inspired DSL for defining Datalog programs.

  `use ExDatalog.Schema` in a module to declare relations, facts, rules,
  and queries. The module then exposes `program/0`, `new/0`,
  `materialize/0,1`, `query/2`, and `query/3`.

  ## Example

      defmodule FamilyRules do
        use ExDatalog.Schema

        relation :parent do
          field :parent, :atom
          field :child, :atom
        end

        relation :ancestor do
          field :ancestor, :atom
          field :descendant, :atom
        end

        fact parent(:alice, :bob)
        fact parent(:bob, :carol)

        rule ancestor(X, Y) do
          parent(X, Y)
        end

        rule ancestor(X, Z) do
          parent(X, Y)
          ancestor(Y, Z)
        end

        query :descendants_of_alice do
          find Y
          where ancestor(:alice, Y)
        end
      end

      {:ok, knowledge} = FamilyRules.materialize()
      FamilyRules.query(:descendants_of_alice, knowledge)
      #=> [:bob, :carol]

  Parameterized `query/3`:

      iex> defmodule SchemaQuery3Doctest do
      ...>   use ExDatalog.Schema
      ...>
      ...>   relation :parent do
      ...>     field(:parent, :atom)
      ...>     field(:child, :atom)
      ...>   end
      ...>
      ...>   fact parent(:alice, :bob)
      ...>
      ...>   query :kids, who: :atom do
      ...>     find(Y)
      ...>
      ...>     where do
      ...>       parent(Who, Y)
      ...>       eq(Who, param(:who))
      ...>     end
      ...>   end
      ...> end
      iex> {:ok, knowledge} = SchemaQuery3Doctest.materialize()
      iex> SchemaQuery3Doctest.query(:kids, knowledge, %{who: :alice})
      {:ok, MapSet.new([{:bob}])}
      iex> SchemaQuery3Doctest.query(:kids, knowledge, %{who: :carol})
      {:ok, MapSet.new()}
      iex> {:error, error} = SchemaQuery3Doctest.query(:kids, knowledge, %{})
      iex> error.reason
      :invalid_parameters

  ## Relation DSL

  Relations declare named schemas with typed fields:

      relation :parent do
        field :parent, :atom
        field :child, :atom
      end

  Supported field types: `:atom`, `:integer`, `:string`, `:decimal`, `:any`. A relation
  must declare at least one field; zero-arity relations are not supported and
  raise `ExDatalog.DSL.CompileError` at compile time.

  ## Fact DSL

  Facts assert ground tuples:

      fact parent(:alice, :bob)

  Bulk facts:

      facts :parent do
        row :alice, :bob
        row :bob, :carol
      end

  ## Rule DSL

  Rules derive new facts. Uppercase identifiers are logic variables,
  lowercase atoms and `:atoms` are constants, and `_` is a wildcard:

      rule ancestor(X, Y) do
        parent(X, Y)
      end

  Negation uses `not_`:

      rule bachelor(p) do
        male(p)
        not_ married(p, _)
      end

  Constraints use named predicates:

      rule high_earner(P) do
        income(P, S)
        gt(S, 100_000)
      end

  Supported constraints: `eq`, `neq`, `gt`, `gte`, `lt`, `lte`,
  `add`, `sub`, `mul`, `div`, `is_integer`, `is_binary`, `is_atom`,
  `starts_with`, `contains`, `member`.

  A rule or query body always reads these names, the aggregate names, and
  `group_by` as built-ins. If a relation or predicate has the same name and
  arity as a built-in used in a body, compilation raises
  `ExDatalog.DSL.CompileError`. Choose another name, such as `in_group`
  instead of `member`.

  ## Query DSL

  Queries define named post-materialization lookups:

      query :all_ancestors do
        find X, Y
        where ancestor(X, Y)
      end

  Legacy single-relation queries operate on materialized knowledge and use
  `Knowledge.match/3` internally. Parameterized conjunctive queries join,
  negate, and bind `param/1`, then run through `ExDatalog.query/4`:

      query :descendants, [:who] do
        find Y
        where do
          ancestor(Who, Y)
          eq(Who, param(:who))
        end
      end

  ## Aggregate Syntax

  Aggregates (`count`, `sum`, `min`, `max`, `avg`, `count_distinct`) are used in rule bodies as
  named predicates. The result variable must appear in the rule head:

      rule dept_count(D, N) do
        emp(E, D)
        count(E, N)
      end

  A rule may compute several aggregates. `sum`, `min`, `max`, and `avg`
  accept integers or Decimals of one numeric domain. Aggregates may not
  appear in recursive rules. Optional `group_by` must name the same
  variables as the non-aggregate head columns.

  ## BEAM Callback Predicates

  Call deterministic Elixir functions from rule bodies:

      predicate :adult?, AgeChecker, :adult?, [:integer], :boolean

      rule active_user(U) do
        user(U, Age)
        adult?(Age)
      end

  Value-returning callbacks bind a result variable:

      predicate :double, Math, :double, [:integer], :value

  Callbacks run in isolated, monitored processes with configurable
  timeout (`:callback_timeout_ms`, default 100ms). Timeouts and exceptions
  return an evaluation error by default. Pass `callback_error: :filter` to
  drop the binding instead.

  ## Backward Compatibility

  The DSL compiles into the existing `Program` builder API. All existing
  builder APIs (`Program.add_relation/3`, `Program.add_fact/3`,
  `Program.add_rule/2,3,4`, `ExDatalog.materialize/2`) continue to work.
  """

  # Names that a rule or query body reads as built-ins, not as relations.
  @aggregate_ops [:count, :sum, :min, :max, :avg, :count_distinct]

  @constraint_ops [
    :eq,
    :neq,
    :gt,
    :gte,
    :lt,
    :lte,
    :add,
    :sub,
    :mul,
    :div,
    :is_integer,
    :is_binary,
    :is_atom,
    :starts_with,
    :contains,
    :member
  ]

  defmodule Field do
    @moduledoc """
    One declared column of a schema relation.

    `name` is the field atom from the DSL. `type` is the declared column type.
    """
    @enforce_keys [:name, :type]
    defstruct [:name, :type]

    @type t :: %__MODULE__{name: atom(), type: ExDatalog.Program.ir_type()}
  end

  defmodule RelationMeta do
    @moduledoc """
    Metadata for a relation declared with the `relation/2` macro.

    `name` is the relation atom. `fields` lists the declared columns in order.
    """
    @enforce_keys [:name, :fields]
    defstruct [:name, :fields]

    @type t :: %__MODULE__{name: atom(), fields: [ExDatalog.Schema.Field.t()]}
  end

  defmodule QueryMeta do
    @moduledoc """
    Metadata for a query declared with the `query/2` macro.

    `name` is the query atom. `relation` is the queried relation name for a
    legacy single-relation query. `pattern` is the match pattern, using `:_`
    for a free position. `find_vars` lists the projected variable names.
    Parameterized conjunctive queries also store `params` and the explicit
    `query` value.
    """
    @enforce_keys [:name, :find_vars]
    defstruct [:name, :relation, :pattern, :find_vars, :query, params: []]

    @type t :: %__MODULE__{
            name: atom(),
            relation: String.t() | nil,
            pattern: [term()] | nil,
            find_vars: [String.t()],
            query: ExDatalog.Query.t() | nil,
            params: [{String.t(), ExDatalog.Value.type_name()}]
          }
  end

  @doc false
  defmacro __using__(_opts) do
    quote do
      import ExDatalog.Schema,
        only: [
          relation: 2,
          fact: 1,
          facts: 2,
          rule: 2,
          query: 2,
          query: 3,
          param: 1,
          wildcard: 0,
          predicate: 5
        ]

      Module.register_attribute(__MODULE__, :ex_datalog_relations, accumulate: true)
      Module.register_attribute(__MODULE__, :ex_datalog_facts, accumulate: true)
      Module.register_attribute(__MODULE__, :ex_datalog_rules, accumulate: true)
      Module.register_attribute(__MODULE__, :ex_datalog_queries, accumulate: true)
      Module.register_attribute(__MODULE__, :ex_datalog_predicates, accumulate: true)
      Module.register_attribute(__MODULE__, :ex_datalog_builtin_calls, accumulate: true)

      @before_compile ExDatalog.Schema
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    # Catches names declared after the rule or query that calls them.
    env.module
    |> Module.get_attribute(:ex_datalog_builtin_calls)
    |> Enum.reverse()
    |> Enum.each(&reject_name_clash!(env.module, &1))

    relations = Module.get_attribute(env.module, :ex_datalog_relations) |> Enum.reverse()
    facts = Module.get_attribute(env.module, :ex_datalog_facts) |> Enum.reverse()
    rules = Module.get_attribute(env.module, :ex_datalog_rules) |> Enum.reverse()
    queries = Module.get_attribute(env.module, :ex_datalog_queries) |> Enum.reverse()
    predicates = Module.get_attribute(env.module, :ex_datalog_predicates) |> Enum.reverse()

    relation_names = MapSet.new(relations, fn rel -> Atom.to_string(rel.name) end)

    Enum.each(facts, fn {rel_name, _values} ->
      unless MapSet.member?(relation_names, Atom.to_string(rel_name)) do
        raise ExDatalog.DSL.CompileError,
          message:
            "fact #{rel_name}: relation #{inspect(Atom.to_string(rel_name))} is not declared"
      end
    end)

    predicate_names = MapSet.new(predicates, fn pred -> Atom.to_string(pred.name) end)
    queries = Enum.map(queries, &resolve_query_callbacks(&1, predicates))
    Enum.each(queries, &validate_query_relations!(&1, relation_names, predicate_names))
    reject_duplicate_query_names!(queries)

    relation_funs =
      Enum.map(relations, fn rel ->
        name = rel.name
        arity = length(rel.fields)
        args = for i <- 1..arity//1, do: Macro.var(:"arg_#{i}", __MODULE__)

        arg_names = Enum.map_join(1..arity//1, ", ", fn i -> "arg_#{i}" end)

        quote do
          @doc """
          Constructs a fact tuple for the `#{unquote(name)}` relation.

              #{unquote(name)}(#{unquote(arg_names)})
              #=> {"#{unquote(name)}", [#{unquote(arg_names)}]}

          Pass the result to `Program.add_fact/2` as a fact tuple.
          """
          @spec unquote(name)(unquote_splicing(Enum.map(args, fn _ -> quote do: term() end))) ::
                  {String.t(), [term()]}
          def unquote(name)(unquote_splicing(args)) do
            {unquote(Atom.to_string(name)), [unquote_splicing(args)]}
          end
        end
      end)

    quote do
      unquote_splicing(relation_funs)

      @doc """
      Returns the `ExDatalog.Program` built from this schema's relations,
      compile-time facts, and rules.

      Use this when all facts are declared at compile time via `fact/1`.
      For runtime facts, use `new/0` and `Program.add_fact/2`.
      """
      @spec program() :: ExDatalog.Program.t()
      def program do
        ExDatalog.Schema.__build_program__(
          unquote(Macro.escape(relations)),
          unquote(Macro.escape(facts)),
          unquote(Macro.escape(rules)),
          unquote(Macro.escape(predicates))
        )
      end

      @doc """
      Returns a blank `ExDatalog.Program` from this schema's relations and
      rules, **without** any compile-time facts.

      Add runtime facts via the pipeable `Program.add_fact/2`:

          DeptCount.new()
          |> Program.add_fact(DeptCount.emp(:alice, :eng))
          |> Program.add_fact(DeptCount.emp(:bob, :eng))
          |> Program.materialize()
      """
      @spec new() :: ExDatalog.Program.t()
      def new do
        ExDatalog.Schema.__build_program__(
          unquote(Macro.escape(relations)),
          [],
          unquote(Macro.escape(rules)),
          unquote(Macro.escape(predicates))
        )
      end

      @doc """
      Materializes this schema's program. Accepts the same options as
      `ExDatalog.materialize/2`.
      """
      @spec materialize(keyword()) ::
              {:ok, ExDatalog.Knowledge.t()}
              | {:partial, ExDatalog.Knowledge.t(), ExDatalog.EvaluationError.t()}
              | {:error, term()}
      def materialize(opts \\ []) do
        ExDatalog.materialize(program(), opts)
      end

      @doc """
      Returns a map of query names to their metadata.
      """
      @spec queries() :: %{atom() => ExDatalog.Schema.QueryMeta.t()}
      def queries do
        unquote(Macro.escape(Map.new(queries, fn q -> {q.name, q} end)))
      end

      @doc """
      Executes a named query against materialized knowledge.

      Returns a list of results. For single-column `find`, returns a list of
      values. For multi-column `find`, returns a list of tuples.

          AncestorRules.query(:descendants_of_alice, knowledge)
      """
      @spec query(atom(), ExDatalog.Knowledge.t()) :: [term()]
      def query(name, knowledge) do
        ExDatalog.Schema.__execute_query__(name, knowledge, unquote(Macro.escape(queries)))
      end

      @doc """
      Executes a parameterized query against a program or a complete snapshot.

      `name` is the query atom declared with `query/3`. `source` is a
      `Program` or a complete `Knowledge` snapshot. `params` is a map of
      declared parameter names to values. Atom keys are converted with
      `Atom.to_string/1`. `opts` accepts the same options as
      `ExDatalog.query/4`, except `on_incomplete: :partial`,
      `strategy: :magic_sets`, and a non-nil `:goal`, which are rejected.

      Returns `{:ok, MapSet.t()}` of projected tuples, or `{:error, error}`.
      Unknown query names raise `ArgumentError`.

          Holdings.query(:for_book, knowledge, %{book: :alpha})
          #=> {:ok, MapSet.new([{:xyz, Decimal.new("30")}])}

          Holdings.query(:for_book, knowledge, %{})
          #=> {:error, %ExDatalog.EvaluationError{reason: :invalid_parameters}}
      """
      @spec query(atom(), ExDatalog.Program.t() | ExDatalog.Knowledge.t(), map(), keyword()) ::
              {:ok, MapSet.t()} | {:error, term()}
      def query(name, source, params, opts \\ []) do
        ExDatalog.Schema.__query_params__(
          name,
          source,
          params,
          opts,
          unquote(Macro.escape(Map.new(queries, fn q -> {q.name, q} end)))
        )
      end
    end
  end

  defp reject_duplicate_query_names!(queries) do
    names = Enum.map(queries, & &1.name)
    duplicates = names -- Enum.uniq(names)

    case duplicates do
      [name | _] ->
        raise ExDatalog.DSL.CompileError, message: "duplicate query name #{inspect(name)}"

      [] ->
        :ok
    end
  end

  defp resolve_query_callbacks(%{query: nil} = query, _predicates), do: query

  defp resolve_query_callbacks(%{query: %ExDatalog.Query{} = query} = meta, predicates) do
    predicate_map = Map.new(predicates, fn pred -> {Atom.to_string(pred.name), pred} end)

    body =
      Enum.map(query.body, fn
        {polarity, %ExDatalog.Atom{} = atom} when polarity in [:positive, :negative] ->
          if polarity == :positive do
            resolve_query_positive_or_callback(atom, predicate_map)
          else
            {polarity, atom}
          end

        other ->
          other
      end)

    %{meta | query: %{query | body: body}}
  end

  defp resolve_query_positive_or_callback(
         %ExDatalog.Atom{relation: rel, terms: terms},
         predicate_map
       ) do
    case Map.get(predicate_map, rel) do
      nil ->
        {:positive, %ExDatalog.Atom{relation: rel, terms: terms}}

      %ExDatalog.Schema.PredicateMeta{} = pred ->
        arg_terms = Enum.map(terms, &query_term/1)

        callback =
          case pred.return_type do
            :boolean ->
              ExDatalog.Callback.new(pred.module, pred.function, arg_terms, nil)

            :value ->
              {args, [result]} = Enum.split(arg_terms, length(arg_terms) - 1)
              ExDatalog.Callback.new(pred.module, pred.function, args, result)
          end

        {:callback, %{callback | arg_types: pred.arg_types}}
    end
  end

  defp validate_query_relations!(q, relation_names, predicate_names) do
    # A lookup query reads one relation. Only a conjunctive body may also
    # call a predicate.
    {needed, declared} =
      if q.query,
        do: {query_relations(q.query), MapSet.union(relation_names, predicate_names)},
        else: {[q.relation], relation_names}

    Enum.each(needed, fn rel ->
      unless MapSet.member?(declared, rel) do
        raise ExDatalog.DSL.CompileError,
          message: "query #{q.name}: relation #{inspect(rel)} is not declared"
      end
    end)
  end

  @doc false
  def __build_program__(relations, facts, rules, predicates \\ []) do
    program = ExDatalog.Program.new()
    predicate_map = Map.new(predicates, fn p -> {Atom.to_string(p.name), p} end)

    program =
      Enum.reduce(relations, program, fn rel_meta, acc ->
        types = Enum.map(rel_meta.fields, & &1.type)

        case ExDatalog.Program.add_relation(acc, Atom.to_string(rel_meta.name), types) do
          {:error, msg} ->
            raise ExDatalog.DSL.CompileError, message: "relation #{rel_meta.name}: #{msg}"

          prog ->
            prog
        end
      end)

    program =
      Enum.reduce(facts, program, fn {rel_name, values}, acc ->
        result = ExDatalog.Program.add_fact(acc, Atom.to_string(rel_name), values)

        case result do
          {:error, msg} ->
            raise ExDatalog.DSL.CompileError,
              message: "fact #{rel_name}(#{Enum.map_join(values, ", ", &inspect/1)}): #{msg}"

          prog ->
            prog
        end
      end)

    program =
      Enum.reduce(rules, program, fn rule_data, acc ->
        {{head_rel, head_terms}, body_literals, constraints, group_by} = rule_data

        head_atom = %ExDatalog.Atom{
          relation: head_rel,
          terms: Enum.map(head_terms, &term_from_parsed/1)
        }

        body =
          Enum.map(body_literals, fn
            {:positive, %ExDatalog.Atom{} = atom} ->
              resolve_positive_or_callback(atom, predicate_map)

            {:negative, %ExDatalog.Atom{} = atom} ->
              {:negative,
               %ExDatalog.Atom{atom | terms: Enum.map(atom.terms, &term_from_parsed/1)}}
          end)

        rule = %{ExDatalog.Rule.new(head_atom, body, constraints) | group_by: group_by}

        case ExDatalog.Program.add_rule(acc, rule) do
          {:error, msg} ->
            raise ExDatalog.DSL.CompileError,
              message: "rule #{head_rel}/#{length(head_terms)}: #{msg}"

          prog ->
            prog
        end
      end)

    validate_rules!(rules)
    program
  end

  defp validate_rules!(rules) do
    Enum.each(rules, fn {{head_rel, head_terms}, body_literals, constraints, _group_by} ->
      head_vars =
        head_terms |> Enum.filter(&match?({:var, _}, &1)) |> Enum.map(fn {:var, n} -> n end)

      positive_vars =
        body_literals
        |> Enum.flat_map(fn
          {:positive, %ExDatalog.Atom{terms: terms}} ->
            Enum.flat_map(terms, fn
              {:var, n} -> [n]
              _ -> []
            end)

          _ ->
            []
        end)

      constraint_vars =
        Enum.flat_map(constraints, fn
          %ExDatalog.Constraint{result: {:var, n}} -> [n]
          %ExDatalog.Constraint{} -> []
          _ -> []
        end)

      safe_vars = (positive_vars ++ constraint_vars) |> Enum.uniq()
      unsafe = head_vars -- safe_vars

      if unsafe != [] do
        raise ExDatalog.DSL.CompileError,
          message:
            "rule #{head_rel}/#{length(head_terms)}: variable(s) #{Enum.join(unsafe, ", ")} appear in the rule head but not in any positive body literal"
      end
    end)

    :ok
  end

  defp term_from_parsed({:var, name}), do: ExDatalog.Term.var(name)
  defp term_from_parsed({:const, value}), do: ExDatalog.Term.from(value)
  defp term_from_parsed(:wildcard), do: ExDatalog.Term.from(:_)

  defp term_from_parsed({:param, _name}) do
    raise ExDatalog.DSL.CompileError, message: "param/1 is only valid in query bodies"
  end

  # A positive body atom whose "relation" matches a declared predicate becomes
  # a callback literal; otherwise it stays a positive atom.
  defp resolve_positive_or_callback(%ExDatalog.Atom{relation: rel, terms: terms}, predicate_map) do
    case Map.get(predicate_map, rel) do
      nil ->
        {:positive, %ExDatalog.Atom{relation: rel, terms: Enum.map(terms, &term_from_parsed/1)}}

      %ExDatalog.Schema.PredicateMeta{} = pred ->
        build_callback_literal(pred, terms)
    end
  end

  defp build_callback_literal(%ExDatalog.Schema.PredicateMeta{} = pred, terms) do
    arg_terms = Enum.map(terms, &term_from_parsed/1)

    case pred.return_type do
      :boolean ->
        callback = ExDatalog.Callback.new(pred.module, pred.function, arg_terms, nil)
        {:callback, %{callback | arg_types: pred.arg_types}}

      :value ->
        {args, [result]} = Enum.split(arg_terms, length(arg_terms) - 1)
        callback = ExDatalog.Callback.new(pred.module, pred.function, args, result)
        {:callback, %{callback | arg_types: pred.arg_types}}
    end
  end

  @doc false
  def __query_params__(name, source, params, opts, queries) when is_list(queries) do
    query_map = Map.new(queries, fn q -> {q.name, q} end)
    __query_params__(name, source, params, opts, query_map)
  end

  def __query_params__(name, source, params, opts, queries) when is_map(queries) do
    case Map.get(queries, name) do
      nil ->
        raise ArgumentError, "unknown query #{inspect(name)}"

      %{query: %ExDatalog.Query{} = query} ->
        ExDatalog.query(source, query, params, opts)

      %{name: lookup_name} ->
        raise ArgumentError,
              "query #{inspect(lookup_name)} is a single-relation lookup; use query/2"
    end
  end

  @doc false
  def __execute_query__(name, knowledge, queries) when is_list(queries) do
    query_map = Map.new(queries, fn q -> {q.name, q} end)
    __execute_query__(name, knowledge, query_map)
  end

  def __execute_query__(name, knowledge, queries) when is_map(queries) do
    case Map.get(queries, name) do
      nil ->
        raise ArgumentError, "unknown query #{inspect(name)}"

      %{query: %ExDatalog.Query{}} ->
        raise ArgumentError, "query #{inspect(name)} is parameterized; use query/3"

      q ->
        pattern = Enum.map(q.pattern, &query_term_to_pattern/1)
        matched = ExDatalog.Knowledge.match(knowledge, q.relation, pattern)

        matched
        |> MapSet.to_list()
        |> Enum.sort()
        |> Enum.map(fn tuple ->
          project_tuple(tuple, q.find_vars, q.pattern)
        end)
    end
  end

  defp project_tuple(tuple, find_vars, pattern) do
    positions =
      find_vars
      |> Enum.map(fn var_name ->
        Enum.find_index(pattern, fn
          {:var, ^var_name} -> true
          _ -> false
        end)
      end)

    case positions do
      [nil] ->
        tuple

      [single_pos] when is_integer(single_pos) ->
        elem(tuple, single_pos)

      _ when is_list(positions) ->
        positions
        |> Enum.filter(&(&1 != nil))
        |> Enum.map(fn pos -> elem(tuple, pos) end)
        |> List.to_tuple()
    end
  end

  defp query_term_to_pattern(:wildcard), do: :_
  defp query_term_to_pattern({:var, _}), do: :_
  defp query_term_to_pattern({:const, value}), do: value

  # --- Relation macro ---

  @doc """
  Declares a relation with typed fields.

      relation :parent do
        field :parent, :atom
        field :child, :atom
      end

  Supported types: `:atom`, `:integer`, `:string`, `:decimal`, `:any`.
  """
  defmacro relation(name, do: block) do
    quote do
      ExDatalog.Schema.__define_relation__(
        __MODULE__,
        unquote(name),
        unquote(Macro.escape(block))
      )
    end
  end

  @doc false
  def __define_relation__(module, name, block) do
    fields = extract_fields(block)

    if fields == [] do
      raise ExDatalog.DSL.CompileError,
        message:
          "relation #{inspect(name)}: a relation must declare at least one field; " <>
            "zero-arity relations are not supported"
    end

    Module.put_attribute(module, :ex_datalog_relations, %ExDatalog.Schema.RelationMeta{
      name: name,
      fields: fields
    })
  end

  defp extract_fields({:__block__, _, expressions}) do
    Enum.flat_map(expressions, &extract_field/1)
  end

  defp extract_fields({:field, _, [name, type]}) do
    [%ExDatalog.Schema.Field{name: name, type: type}]
  end

  defp extract_fields(single) do
    extract_field(single)
  end

  defp extract_field({:field, _, [name, type]}) do
    [%ExDatalog.Schema.Field{name: name, type: type}]
  end

  defp extract_field(other) do
    raise ExDatalog.DSL.CompileError,
      message: "unrecognized expression in relation block: #{inspect(other)}"
  end

  # --- Fact macros ---

  @doc """
  Declares a ground fact.

      fact parent(:alice, :bob)

  The relation must be declared before the fact.
  """
  defmacro fact(rel_call) do
    {rel_name, args} = parse_rel_call(rel_call)

    quote do
      ExDatalog.Schema.__register_fact__(
        __MODULE__,
        unquote(rel_name),
        unquote(Macro.escape(args))
      )
    end
  end

  @doc false
  def __register_fact__(module, rel_name, args) do
    Module.put_attribute(module, :ex_datalog_facts, {rel_name, Enum.map(args, &fact_value/1)})
  end

  defp fact_value({:-, _, [integer]}) when is_integer(integer), do: -integer

  defp fact_value({:decimal, _, [string]}) when is_binary(string) do
    case ExDatalog.Value.parse_decimal(string) do
      {:ok, decimal} ->
        decimal

      {:error, reason} ->
        raise ExDatalog.DSL.CompileError,
          message: "invalid decimal literal #{inspect(string)}: #{inspect(reason)}"
    end
  end

  defp fact_value(value), do: value

  @doc """
  Declares multiple facts for the same relation.

      facts :parent do
        row :alice, :bob
        row :bob, :carol
      end
  """
  defmacro facts(rel_name, do: block) do
    rows = extract_rows(block)

    quote do
      ExDatalog.Schema.__register_facts__(
        __MODULE__,
        unquote(rel_name),
        unquote(Macro.escape(rows))
      )
    end
  end

  @doc false
  def __register_facts__(module, rel_name, rows) do
    Enum.each(rows, fn args ->
      Module.put_attribute(module, :ex_datalog_facts, {rel_name, Enum.map(args, &fact_value/1)})
    end)
  end

  defp extract_rows({:__block__, _, expressions}) do
    Enum.flat_map(expressions, &extract_row/1)
  end

  defp extract_rows({:row, _, args}) do
    [args]
  end

  defp extract_rows(other) do
    raise ExDatalog.DSL.CompileError,
      message: "unrecognized expression in facts block: #{inspect(other)}"
  end

  defp extract_row({:row, _, args}), do: [args]

  defp extract_row(other) do
    raise ExDatalog.DSL.CompileError,
      message: "unrecognized expression in facts block: #{inspect(other)}"
  end

  # --- Rule macro ---

  @doc """
  Declares a Datalog rule.

  Uppercase identifiers in the head and body are logic variables.
  Lowercase atoms and `:atoms` are constants. `_` is a wildcard.

      rule ancestor(X, Y) do
        parent(X, Y)
      end

  Negation uses `not_`:

      rule bachelor(P) do
        male(P)
        not_ married(P, _)
      end

  Constraints use named predicates:

      rule high_earner(P) do
        income(P, S)
        gt(S, 100_000)
      end
  """
  defmacro rule(head, do: body) do
    quote do
      ExDatalog.Schema.__register_rule__(
        __MODULE__,
        unquote(Macro.escape(head)),
        unquote(Macro.escape(body))
      )
    end
  end

  @doc false
  def __register_rule__(module, head, body) do
    {head_rel, head_terms} = parse_rule_head(head)
    register_builtin_calls(module, "rule #{head_rel}/#{length(head_terms)}", body)
    {body_literals, constraints, group_by} = parse_rule_body(body)

    rule_data = {{head_rel, head_terms}, body_literals, constraints, group_by}
    Module.put_attribute(module, :ex_datalog_rules, rule_data)
  end

  # A body call such as `member(X, G)` is read as the built-in, so a relation or
  # predicate of the same name and arity would be silently ignored.
  defp register_builtin_calls(module, owner, body) do
    body
    |> body_expressions()
    |> Enum.flat_map(&builtin_call/1)
    |> Enum.each(fn {kind, op, arity} ->
      call = {owner, kind, op, arity}
      reject_name_clash!(module, call)
      Module.put_attribute(module, :ex_datalog_builtin_calls, call)
    end)
  end

  defp body_expressions({:__block__, _, expressions}), do: expressions
  defp body_expressions(expression), do: [expression]

  # A literal list cannot be a relation argument, so this is always the constraint.
  defp builtin_call({:member, _, [_element, list]}) when is_list(list), do: []

  defp builtin_call({op, _, args}) when op in @constraint_ops and is_list(args),
    do: [{"constraint", op, length(args)}]

  defp builtin_call({op, _, [_input, _result]}) when op in @aggregate_ops,
    do: [{"aggregate", op, 2}]

  defp builtin_call({:group_by, _, args}) when is_list(args),
    do: [{"clause", :group_by, length(args)}]

  defp builtin_call(_other), do: []

  defp reject_name_clash!(module, {owner, kind, op, arity}) do
    relations = Module.get_attribute(module, :ex_datalog_relations)
    predicates = Module.get_attribute(module, :ex_datalog_predicates)

    declared =
      cond do
        Enum.any?(relations, &(&1.name == op and length(&1.fields) == arity)) -> "relation"
        Enum.any?(predicates, &(&1.name == op and predicate_arity(&1) == arity)) -> "predicate"
        true -> nil
      end

    if declared do
      raise ExDatalog.DSL.CompileError,
        message:
          "#{owner}: #{op}/#{arity} is ambiguous because #{declared} #{inspect(op)} has the " <>
            "same name as the built-in #{op} #{kind}; rename the #{declared}"
    end
  end

  defp predicate_arity(%{return_type: :value, arg_types: types}), do: length(types) + 1
  defp predicate_arity(%{arg_types: types}), do: length(types)

  defp parse_rule_head({head_atom, _context, args}) when is_atom(head_atom) and is_list(args) do
    {Atom.to_string(head_atom), Enum.map(args, &parse_term/1)}
  end

  defp parse_rule_head({head_atom, _context, nil}) when is_atom(head_atom) do
    {Atom.to_string(head_atom), []}
  end

  defp parse_rule_head(_other) do
    raise ExDatalog.DSL.CompileError,
      message: "rule head must be a relation call like `ancestor(X, Y)`"
  end

  defp parse_term({:wildcard, _, []}) do
    :wildcard
  end

  defp parse_term({var_name, _, nil}) when is_atom(var_name) do
    var_str = Atom.to_string(var_name)

    cond do
      var_str == "_" -> :wildcard
      var_str =~ ~r/^[A-Z]/ -> {:var, var_str}
      true -> {:const, var_name}
    end
  end

  defp parse_term({:__aliases__, _, [alias_name]}) when is_atom(alias_name) do
    {:var, Atom.to_string(alias_name)}
  end

  defp parse_term(atom) when is_atom(atom) do
    Atom.to_string(atom) |> create_term()
  end

  defp parse_term(integer) when is_integer(integer), do: {:const, integer}
  defp parse_term(string) when is_binary(string), do: {:const, string}
  defp parse_term({:-, _, [integer]}) when is_integer(integer), do: {:const, -integer}

  defp parse_term({:param, _, [name]}) when is_atom(name) do
    {:param, Atom.to_string(name)}
  end

  defp parse_term({:decimal, _, [string]}) when is_binary(string) do
    case ExDatalog.Value.parse_decimal(string) do
      {:ok, decimal} ->
        {:const, decimal}

      {:error, reason} ->
        raise ExDatalog.DSL.CompileError,
          message: "invalid decimal literal #{inspect(string)}: #{inspect(reason)}"
    end
  end

  defp parse_term({:agg, _, _args}) do
    raise ExDatalog.DSL.CompileError,
      message: "use count/sum/min/max/avg/count_distinct for aggregates"
  end

  defp parse_term({op, _, _args}) when op in [:count, :sum, :min, :max, :avg, :count_distinct] do
    raise ExDatalog.DSL.CompileError,
      message:
        "aggregate #{op}/2 cannot appear in a rule head or as a term; " <>
          "place it in the rule body (e.g. `#{op}(X, Result)`) and use Result in the head"
  end

  defp parse_term(other) do
    raise ExDatalog.DSL.CompileError,
      message: "unsupported term in DSL: #{inspect(other)}"
  end

  defp create_term(name) when is_binary(name) do
    cond do
      name == "_" -> :wildcard
      String.match?(name, ~r/^[A-Z]/) -> {:var, name}
      true -> {:const, String.to_atom(name)}
    end
  end

  defp parse_rule_body({:__block__, _, expressions}) do
    expressions
    |> Enum.map(&parse_body_call/1)
    |> Enum.reduce({[], [], nil}, fn
      {:positive, atom}, {body, constraints, group_by} ->
        {body ++ [{:positive, atom}], constraints, group_by}

      {:negative, atom}, {body, constraints, group_by} ->
        {body ++ [{:negative, atom}], constraints, group_by}

      {:constraint, c}, {body, constraints, group_by} ->
        {body, constraints ++ [c], group_by}

      {:group_by, vars}, {body, constraints, _group_by} ->
        {body, constraints, vars}
    end)
  end

  defp parse_rule_body(single_expr) do
    parse_rule_body({:__block__, [], [single_expr]})
  end

  defp parse_body_call({:not_, _, [rel_call]}) do
    {rel_name, args} = parse_rel_call(rel_call)
    terms = Enum.map(args, &parse_term/1)
    {:negative, %ExDatalog.Atom{relation: Atom.to_string(rel_name), terms: terms}}
  end

  defp parse_body_call({:not_, _, [rel_call, _opts]}) do
    parse_body_call({:not_, [], [rel_call]})
  end

  defp parse_body_call({:agg, _, _args}) do
    raise ExDatalog.DSL.CompileError,
      message: "use count/sum/min/max/avg/count_distinct for aggregates"
  end

  defp parse_body_call({:group_by, _, args}) when is_list(args) do
    vars =
      Enum.map(args, fn
        {name, _, nil} when is_atom(name) ->
          Atom.to_string(name)

        {:__aliases__, _, [name]} when is_atom(name) ->
          Atom.to_string(name)

        other ->
          raise ExDatalog.DSL.CompileError, message: "invalid group_by #{inspect(other)}"
      end)

    {:group_by, vars}
  end

  Enum.each(@aggregate_ops, fn op ->
    defp parse_body_call({unquote(op), _, [input, result]}) do
      {:constraint, build_aggregate(unquote(op), input, result)}
    end
  end)

  Enum.each(@constraint_ops, fn op ->
    defp parse_body_call({unquote(op), _, args}) when is_list(args) do
      {:constraint, build_constraint(unquote(op), args)}
    end
  end)

  defp parse_body_call({rel_atom, _, args}) when is_atom(rel_atom) and is_list(args) do
    terms = Enum.map(args, &parse_term/1)
    {:positive, %ExDatalog.Atom{relation: Atom.to_string(rel_atom), terms: terms}}
  end

  defp parse_body_call({rel_atom, _, nil}) when is_atom(rel_atom) do
    {:positive, %ExDatalog.Atom{relation: Atom.to_string(rel_atom), terms: []}}
  end

  defp parse_body_call(other) do
    raise ExDatalog.DSL.CompileError,
      message: "unsupported body expression in rule: #{inspect(other)}"
  end

  constraint_2_arity = [:eq, :neq, :gt, :gte, :lt, :lte, :starts_with, :contains]
  constraint_3_arity = [:add, :sub, :mul, :div]
  constraint_1_arity = [:is_integer, :is_binary, :is_atom]
  constraint_member = [:member]

  Enum.each(constraint_2_arity, fn op ->
    defp build_constraint(unquote(op), [left, right]) do
      ExDatalog.Constraint.from_tuple({unquote(op), parse_term(left), parse_term(right)})
    end
  end)

  Enum.each(constraint_3_arity, fn op ->
    defp build_constraint(unquote(op), [left, right, result]) do
      ExDatalog.Constraint.from_tuple(
        {unquote(op), parse_term(left), parse_term(right), parse_term(result)}
      )
    end
  end)

  Enum.each(constraint_1_arity, fn op ->
    defp build_constraint(unquote(op), [arg]) do
      ExDatalog.Constraint.from_tuple({unquote(op), parse_term(arg)})
    end
  end)

  Enum.each(constraint_member, fn op ->
    defp build_constraint(unquote(op), [elem, list_or_var]) do
      left = parse_term(elem)
      right = if is_list(list_or_var), do: {:const, list_or_var}, else: parse_term(list_or_var)
      ExDatalog.Constraint.from_tuple({unquote(op), left, right})
    end
  end)

  defp build_aggregate(op, input, result) do
    ExDatalog.Constraint.from_tuple({op, parse_term(input), parse_term(result)})
  end

  defp build_constraint(op, args) do
    raise ExDatalog.DSL.CompileError,
      message: "unsupported constraint #{op}/#{length(args)}: #{inspect(args)}"
  end

  # --- Query macro ---

  @doc """
  Declares a named post-materialization query.

      query :descendants_of_alice do
        find y
        where ancestor(:alice, y)
      end

  The `find` clause specifies which variables to extract.
  The `where` clause specifies the relation and pattern to match.

      query :descendants_of_alice do
        find Y
        where ancestor(:alice, Y)
      end
  """
  defmacro query(name, do: block) do
    quote do
      ExDatalog.Schema.__register_query__(__MODULE__, unquote(name), unquote(Macro.escape(block)))
    end
  end

  @doc """
  Declares a parameterized conjunctive query.

      query :positions_above, book: :atom, threshold: :decimal do
        find(Inst, Qty, Total)
        where do
          instrument_pnl(Book, Inst, Qty, _, _, _, _, Total)
          eq(Book, param(:book))
          gt(Total, param(:threshold))
        end
      end
  """
  defmacro query(name, params, do: block) do
    quote do
      ExDatalog.Schema.__register_param_query__(
        __MODULE__,
        unquote(name),
        unquote(params),
        unquote(Macro.escape(block))
      )
    end
  end

  @doc """
  Refers to a query parameter inside a parameterized query body.

      eq(Book, param(:book))
  """
  defmacro param(name) when is_atom(name) do
    quote do: {:param, unquote(name)}
  end

  @doc false
  def __register_query__(module, name, block) do
    if conjunctive_query_block?(block) do
      __register_param_query__(module, name, [], block)
    else
      register_legacy_query(module, name, block)
    end
  end

  @doc false
  def __register_param_query__(module, name, params, block) do
    {find_vars, body_block} = parse_conjunctive_query_block(name, block)
    register_builtin_calls(module, "query #{name}", body_block)
    {body_literals, constraints, group_by} = parse_rule_body(body_block)

    if group_by do
      raise ExDatalog.DSL.CompileError,
        message: "query #{name}: group_by is not allowed in a query"
    end

    if Enum.any?(constraints, &ExDatalog.Constraint.aggregate_op?(&1.op)) do
      raise ExDatalog.DSL.CompileError,
        message:
          "query #{name}: aggregates are not allowed in a query body; query a materialized aggregate relation"
    end

    declared = normalize_query_params(name, params)
    relations = Module.get_attribute(module, :ex_datalog_relations) || []
    inferred = infer_param_types(declared, body_literals, constraints, relations)

    body =
      Enum.map(body_literals, fn {polarity, %ExDatalog.Atom{} = atom} ->
        {polarity, %ExDatalog.Atom{atom | terms: Enum.map(atom.terms, &query_term/1)}}
      end)

    query = %ExDatalog.Query{
      name: name,
      params: inferred,
      find: find_vars,
      body: body,
      constraints: Enum.map(constraints, &query_constraint/1)
    }

    case ExDatalog.Query.validate(query) do
      :ok ->
        Module.put_attribute(module, :ex_datalog_queries, %ExDatalog.Schema.QueryMeta{
          name: name,
          relation: nil,
          pattern: nil,
          find_vars: find_vars,
          query: query,
          params: inferred
        })

      {:error, error} ->
        raise ExDatalog.DSL.CompileError,
          message: "query #{name}: #{ExDatalog.EvaluationError.message(error)}"
    end
  end

  defp register_legacy_query(module, name, block) do
    {find_vars, relation, pattern} = parse_query_block(block)

    where_vars =
      pattern
      |> Enum.filter(&match?({:var, _}, &1))
      |> Enum.map(fn {:var, n} -> n end)
      |> MapSet.new()

    missing = MapSet.difference(MapSet.new(find_vars), where_vars)

    if MapSet.size(missing) > 0 do
      raise ExDatalog.DSL.CompileError,
        message:
          "query #{name}: find variable(s) #{Enum.join(MapSet.to_list(missing), ", ")} not present in where pattern"
    end

    Module.put_attribute(module, :ex_datalog_queries, %ExDatalog.Schema.QueryMeta{
      name: name,
      relation: relation,
      pattern: pattern,
      find_vars: find_vars
    })
  end

  defp parse_query_block({:__block__, _, expressions}) do
    find_vars = []
    relation = nil

    Enum.reduce(expressions, {find_vars, relation}, fn
      {:find, _, vars}, {_, rel} ->
        vars_list = if is_list(vars), do: vars, else: [vars]
        var_names = Enum.map(vars_list, &extract_var_name/1)
        {var_names, rel}

      {:where, _, [{rel_atom, _, args}]}, {find_vars, _} ->
        {find_vars, Atom.to_string(rel_atom), Enum.map(args, &parse_query_term/1)}

      {:where, _, [{rel_atom, _, nil}]}, {find_vars, _} ->
        {find_vars, Atom.to_string(rel_atom), []}
    end)
  end

  defp parse_query_block({:find, _, [_find_var]}) do
    raise ExDatalog.DSL.CompileError,
      message: "query requires a `where` clause (e.g., `where relation(X, Y)`)"
  end

  defp parse_query_block(_other) do
    raise ExDatalog.DSL.CompileError,
      message: "query requires `find` and `where` clauses"
  end

  defp conjunctive_query_block?({:__block__, _, expressions}) do
    Enum.any?(expressions, &match?({:where, _, [[do: _]]}, &1))
  end

  defp conjunctive_query_block?(_), do: false

  defp parse_conjunctive_query_block(name, {:__block__, _, expressions}) do
    {find_vars, body} =
      Enum.reduce(expressions, {nil, nil}, fn
        {:find, _, vars}, {_find, body} ->
          vars_list = if is_list(vars), do: vars, else: [vars]
          {Enum.map(vars_list, &extract_var_name/1), body}

        {:where, _, [[do: body]]}, {find, _body} ->
          {find, body}

        other, _acc ->
          raise ExDatalog.DSL.CompileError,
            message: "query #{name}: unsupported clause #{inspect(other)}"
      end)

    cond do
      is_nil(find_vars) ->
        raise ExDatalog.DSL.CompileError, message: "query #{name}: missing `find` clause"

      is_nil(body) ->
        raise ExDatalog.DSL.CompileError,
          message: "query #{name}: missing `where do` body"

      true ->
        {find_vars, body}
    end
  end

  defp parse_conjunctive_query_block(name, _block) do
    raise ExDatalog.DSL.CompileError,
      message: "query #{name}: parameterized queries need `find` and `where do` clauses"
  end

  defp normalize_query_params(name, params) when is_list(params) do
    Enum.map(params, fn
      param when is_atom(param) ->
        {Atom.to_string(param), :any}

      {param, type} when is_atom(param) ->
        unless ExDatalog.Value.valid_type?(type) do
          raise ExDatalog.DSL.CompileError,
            message: "query #{name}: invalid parameter type #{inspect(type)}"
        end

        {Atom.to_string(param), type}

      other ->
        raise ExDatalog.DSL.CompileError,
          message: "query #{name}: invalid parameter #{inspect(other)}"
    end)
  end

  defp infer_param_types(declared, body_literals, constraints, relations) do
    schemas =
      Map.new(relations, fn rel ->
        {Atom.to_string(rel.name), Enum.map(rel.fields, & &1.type)}
      end)

    from_atoms =
      Enum.reduce(body_literals, %{}, fn {_polarity, atom}, acc ->
        types = Map.get(schemas, atom.relation, [])

        atom.terms
        |> Enum.zip(types)
        |> Enum.reduce(acc, fn
          {{:param, param}, type}, inner -> put_param_type(inner, param, type)
          _, inner -> inner
        end)
      end)

    var_types = infer_var_types(body_literals, schemas)

    from_constraints =
      Enum.reduce(constraints, from_atoms, fn constraint, acc ->
        infer_constraint_param(constraint, var_types, acc)
      end)

    Enum.map(declared, fn {param, declared_type} ->
      inferred = Map.get(from_constraints, param, declared_type)

      type =
        cond do
          declared_type != :any and inferred != :any and declared_type != inferred ->
            raise ExDatalog.DSL.CompileError,
              message:
                "query parameter #{param}: declared #{inspect(declared_type)} conflicts with #{inspect(inferred)}"

          declared_type != :any ->
            declared_type

          true ->
            inferred
        end

      {param, type}
    end)
  end

  defp infer_var_types(body_literals, schemas) do
    Enum.reduce(body_literals, %{}, fn {_polarity, atom}, acc ->
      types = Map.get(schemas, atom.relation, [])

      atom.terms
      |> Enum.zip(types)
      |> Enum.reduce(acc, fn
        {{:var, var}, type}, inner -> Map.put_new(inner, var, type)
        _, inner -> inner
      end)
    end)
  end

  defp infer_constraint_param(
         %ExDatalog.Constraint{op: op, left: left, right: right},
         var_types,
         acc
       )
       when op in [:eq, :neq, :gt, :gte, :lt, :lte] do
    acc
    |> maybe_param_from_var(left, right, var_types)
    |> maybe_param_from_var(right, left, var_types)
  end

  defp infer_constraint_param(_constraint, _var_types, acc), do: acc

  defp maybe_param_from_var(acc, {:param, param}, {:var, var}, var_types) do
    case Map.get(var_types, var) do
      nil -> acc
      type -> put_param_type(acc, param, type)
    end
  end

  defp maybe_param_from_var(acc, _left, _right, _var_types), do: acc

  defp put_param_type(acc, param, type) do
    case Map.get(acc, param) do
      nil ->
        Map.put(acc, param, type)

      ^type ->
        acc

      :any ->
        Map.put(acc, param, type)

      other when type == :any ->
        Map.put(acc, param, other)

      other ->
        raise ExDatalog.DSL.CompileError,
          message:
            "query parameter #{param}: conflicting types #{inspect(other)} and #{inspect(type)}"
    end
  end

  defp query_term({:param, name}), do: {:param, name}
  defp query_term(term), do: term_from_parsed(term)

  defp query_constraint(%ExDatalog.Constraint{} = constraint), do: constraint

  defp query_relations(%ExDatalog.Query{body: body}) do
    body
    |> Enum.flat_map(fn
      {:positive, %{relation: rel}} -> [rel]
      {:negative, %{relation: rel}} -> [rel]
      _ -> []
    end)
    |> Enum.uniq()
  end

  defp parse_query_term({:__aliases__, _, [alias_name]} = _var) when is_atom(alias_name) do
    {:var, Atom.to_string(alias_name)}
  end

  defp parse_query_term({_var_name, _, nil} = var) when is_tuple(var) do
    parse_term(var)
  end

  defp parse_query_term(atom) when is_atom(atom) do
    parse_term(atom)
  end

  defp parse_query_term(integer) when is_integer(integer), do: {:const, integer}
  defp parse_query_term(string) when is_binary(string), do: {:const, string}

  defp extract_var_name({:__aliases__, _, [alias_name]}) when is_atom(alias_name) do
    Atom.to_string(alias_name)
  end

  defp extract_var_name({var_name, _, nil}) when is_atom(var_name) do
    Atom.to_string(var_name)
  end

  # --- Helpers ---

  defp parse_rel_call({rel_atom, _, args}) when is_atom(rel_atom) and is_list(args) do
    {rel_atom, args}
  end

  defp parse_rel_call({rel_atom, _, nil}) when is_atom(rel_atom) do
    {rel_atom, []}
  end

  defp parse_rel_call(rel_atom) when is_atom(rel_atom) do
    {rel_atom, []}
  end

  @doc """
  Explicit wildcard for use in rule bodies and queries.

  Inside DSL rule and query bodies, `_` is treated as a wildcard.
  If Elixir's treatment of `_` as a special form causes issues,
  use `wildcard()` as an explicit alternative.

  ## Examples

      iex> ExDatalog.Schema.wildcard()
      :wildcard

      rule bachelor(P) do
        male(P)
        not_ married(P, _)
      end
  """
  @spec wildcard() :: :wildcard
  def wildcard, do: :wildcard

  @doc """
  Declares a BEAM callback predicate usable in rule bodies.

      predicate :adult?, MyPredicates, :adult?, [:integer], :boolean

      rule adult(Name) do
        person(Name, Age)
        adult?(Age)
      end

  Arguments:

  - `name` — the predicate name used in rule bodies.
  - `module` / `function` — the Elixir function to call.
  - `arg_types` — declared types of the arguments passed to the function,
    one per argument. A `:value` predicate does not list its result. A
    different number of types is a validation error. Each value is checked
    before the call, and a mismatch is a `:type_mismatch` evaluation error.
  - `return_type` — `:boolean` (filter) or `:value` (binds the last argument
    position as the result variable).

  For `:value` predicates, the **last** argument in the rule-body call is the
  result variable; the remaining arguments are passed to the function.

  The referenced `module.function` is called at evaluation time in an
  isolated, monitored process. A `:callback_timeout_ms` option
  (default 100ms) applies to each call. A timeout, an exception, or an
  invalid result is an evaluation error unless `callback_error: :filter`
  is set.
  """
  defmacro predicate(name, module, function, arg_types, return_type) do
    quote do
      ExDatalog.Schema.__register_predicate__(
        __MODULE__,
        unquote(name),
        unquote(module),
        unquote(function),
        unquote(Macro.escape(arg_types)),
        unquote(return_type)
      )
    end
  end

  @doc false
  def __register_predicate__(mod, name, module, function, arg_types, return_type)
      when is_atom(name) and is_atom(module) and is_atom(function) and is_list(arg_types) and
             return_type in [:boolean, :value] do
    Enum.each(arg_types, fn type ->
      unless ExDatalog.Value.valid_type?(type) do
        raise ExDatalog.DSL.CompileError,
          message: "predicate #{inspect(name)}: unknown argument type #{inspect(type)}"
      end
    end)

    Module.put_attribute(mod, :ex_datalog_predicates, %ExDatalog.Schema.PredicateMeta{
      name: name,
      module: module,
      function: function,
      arg_types: arg_types,
      return_type: return_type
    })
  end
end
