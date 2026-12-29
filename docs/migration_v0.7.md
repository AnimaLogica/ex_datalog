# Migrating from v0.6 to v0.7

ExDatalog v0.7.0 tightens evaluation, types, and queries. Valid v0.6
programs that already used declared types and complete evaluation keep the
same derived facts. Several previously accepted unsafe or invalid programs
now fail.

## Incomplete evaluation

v0.6 could return `{:ok, knowledge}` after a timeout or iteration limit and
continue into later strata. v0.7 stops later strata and fails closed.

```elixir
case ExDatalog.materialize(program, max_iterations: 10) do
  {:ok, knowledge} -> knowledge
  {:error, error} -> error
end
```

Pass `on_incomplete: :partial` to receive `{:partial, knowledge, error}`.
A partial result is marked incomplete and must not be used as a finished
authorization or count.

`max_iterations` counts productive iterations. Reaching the limit is
incomplete only when another pass would derive a new fact. The old
`iteration_limit` option is rejected.

## Callbacks

A callback that returns `false` still filters the binding. A raise,
timeout, or invalid result is now an error by default.

```elixir
ExDatalog.materialize(program, callback_error: :filter)
```

`callback_error: :filter` restores the v0.6 behavior. It is unsafe for
negative authorization, because a failed callback looks the same as a
false one.

## Types

Declared column types are enforced on facts, constants, derived heads, and
callback arguments that declare `arg_types`. A derived value of the wrong
type is `reason: :type_mismatch`. A relation type `:banana`, or a string
in an `:integer` column, is a validation error. `:any` remains an escape
hatch over supported ground values.

The number of `arg_types` must match the number of arguments.

Decimal overflow, in arithmetic or in `sum` and `avg`, is
`reason: :arithmetic_limit`. An error raised while a rule runs carries
`stratum`, `rule_id`, `iterations`, and `elapsed_ms`. Mixed or non-numeric
aggregate input on an `:any` column is `reason: :invalid_aggregate_input`.
A `sum`, `min`, `max`, or `avg` over a declared `:atom` or `:string`
column is a validation error. List constants that contain unsupported
values, and `{:param, name}` in an ordinary builder rule, are validation
errors.

Integer `1`, float `1.0`, and Decimal `1` are different facts. Decimal
`1.0` and `1.00` are the same fact. Convert explicitly; do not turn a
float into a Decimal on a money path.

```elixir
fact price(decimal("10.00"))
fact qty(-5)
```

Decimal is a required dependency (`~> 3.2`).

## Already-bound outputs

If an arithmetic or callback result variable is already bound, the result
is an equality check. It does not overwrite the bound value.

```elixir
# v0.6 derived good(1, 2, 3) from t(1, 2, 99) and add(X, Y, Z)
# v0.7 derives nothing, because 1 + 2 is not 99
```

An aggregate output that is already bound is a validation error.

## Aggregates

A rule may compute several aggregates. `avg` and `count_distinct` are
available. `group_by` must name the same variables as the non-aggregate
head columns.

An aggregate cannot read another aggregate's output in the same rule.
Write a second rule for that filter. Recursion through an aggregate across
relations is a validation error.

## Queries

Legacy `query/2` helpers still return a sorted list for a single-relation
lookup. Parameterized conjunctive queries are explicit values:

```elixir
query = ExDatalog.Query.new(
  params: [{"who", :atom}],
  find: ["Y"],
  body: [{:positive, ExDatalog.Atom.new("ancestor", [{:param, "who"}, ExDatalog.Term.var("Y")])}]
)

{:ok, rows} = ExDatalog.query(program, query, %{who: :alice})
```

A schema can declare the same query:

```elixir
query :descendants, [:who] do
  find Y
  where do
    ancestor(Who, Y)
    eq(Who, param(:who))
  end
end

{:ok, rows} = Family.query(:descendants, knowledge, %{who: :alice})
```

Results are an unordered set. Querying a snapshot does not rerun base
rules. An incomplete snapshot, or a goal-scoped snapshot whose needed
relation was truncated, is rejected with `reason: :incomplete_snapshot`.
A snapshot produced with magic sets is rejected for every query.
Unknown relations and malformed query definitions use `:invalid_query`.
Parameter maps that do not match the declared query use
`:invalid_parameters`. `:invalid_option` is reserved for bad options,
including `on_incomplete: :partial`, `:goal`, and `strategy: :magic_sets`
on `query/4`.

## Goal scope

A magic-set or goal-filtered result is complete for the requested goal
relation only. Unrelated relations are not claimed complete after that
restriction.

## Options

Unknown `materialize/2` options are errors. Check the spelling of
`on_incomplete`, `callback_error`, and `max_iterations`.
