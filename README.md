# ExDatalog

A production-grade Datalog engine for Elixir.

ExDatalog implements bottom-up Datalog evaluation using semi-naive fixpoint
computation. Programs are built with a declarative builder API, validated,
compiled to an engine-neutral IR, and evaluated by a pluggable backend.

[![Hex.pm](https://img.shields.io/hexpm/v/ex_datalog.svg)](https://hex.pm/packages/ex_datalog)
[![Hex.pm](https://img.shields.io/hexpm/dt/ex_datalog.svg)](https://hex.pm/packages/ex_datalog)
[![Hex.pm](https://img.shields.io/hexpm/l/ex_datalog.svg)](https://hex.pm/packages/ex_datalog)
[![HexDocs.pm](https://img.shields.io/badge/hex-docs-lightgreen.svg)](https://hexdocs.pm/ex_datalog)
[![Coverage Status](https://coveralls.io/repos/github/AnimaLogica/ex_datalog/badge.svg?branch=main)](https://coveralls.io/github/AnimaLogica/ex_datalog?branch=main)

**New to Datalog?** Read the [What is Datalog?](docs/what-is-datalog.md) guide
for a comprehensive introduction covering history, concepts, industry use cases,
and how Datalog can serve as a knowledge layer for LLMs.

### Why Datalog Matters

Datalog remains one of the most elegant ways to express:

- recursive queries;
- graph traversal;
- rule-based systems;
- derived knowledge;
- dependency analysis;
- provenance tracking;
- temporal reasoning;
- incremental computation.

It continues to influence modern databases, compilers, static analysis tools, knowledge graphs, authorization systems, and AI reasoning engines.

## Features

- **Builder API** for constructing programs (relations, facts, rules, constraints)
- **Schema DSL** — Ecto-inspired macros for declaring relations, facts, rules, and queries
- **Constraint types**: comparisons, arithmetic, type predicates, string predicates, membership
- **Aggregates**: `count`, `sum`, `min`, `max`, `avg`, `count_distinct`, with optional `group_by`
- **Decimal terms** with exact identity and arithmetic
- **Parameterized conjunctive queries** via `ExDatalog.query/4`
- **BEAM callback predicates**: call deterministic Elixir functions from rules (timeout-isolated)
- **Negation** with stratified evaluation
- **Recursive rules** with semi-naive fixpoint evaluation
- **Query planner** (`ExDatalog.Planner`) with `explain_plan/1,2`
- **Magic sets** (experimental): demand-driven evaluation via `strategy: :magic_sets`
- **Post-materialization queries** (`query` macro with `find`/`where`, including joins and `param/1`)
- **Pluggable storage backends**: `Storage.Map` (default, on-heap) and `Storage.ETS` (off-heap, concurrent reads)
- **Provenance / derivation explain** (`explain: true`)
- **Telemetry** integration (`:telemetry` events for query/planner lifecycle)
- **Deterministic**: same program + same facts = same result regardless of backend
- 1,355 tests, 0 failures, credo clean

## Installation

Add `ex_datalog` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:ex_datalog, "~> 0.7.1"}
  ]
end
```

## Quick Start

### DSL (Schema macro)

The recommended way to define Datalog programs in v0.4.0+:

```elixir
defmodule AncestorRules do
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
  fact parent(:carol, :dave)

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

{:ok, knowledge} = AncestorRules.materialize()
AncestorRules.query(:descendants_of_alice, knowledge)
#=> [:bob, :carol, :dave]
```

Uppercase identifiers in rule bodies are logic variables. Constants use
atom syntax (`:alice`). Use `_` or `wildcard()` for wildcards. Negation
uses `not_`:

```elixir
rule bachelor(P) do
  male(P)
  not_ married(P, _)
end
```

Constraints use named predicates:

```elixir
rule high_earner(P) do
  income(P, S)
  gt(S, 100_000)
end
```

The builder API (`Program.add_rule`, `Program.add_fact`, etc.) remains
fully supported as the lower-level interface.

### Builder API

### Transitive closure

The classic Datalog example: compute all ancestors from parent facts.

```elixir
alias ExDatalog
alias ExDatalog.{Program, Knowledge}

{:ok, knowledge} =
  Program.new()
  |> Program.add_relation("parent", [:atom, :atom])
  |> Program.add_relation("ancestor", [:atom, :atom])
  |> Program.add_fact("parent", [:alice, :bob])
  |> Program.add_fact("parent", [:bob, :carol])
  |> Program.add_fact("parent", [:carol, :dave])
  |> Program.add_rule(
    {"ancestor", [:X, :Y]},
    [{:positive, {"parent", [:X, :Y]}}]
  )
  |> Program.add_rule(
    {"ancestor", [:X, :Z]},
    [
      {:positive, {"parent", [:X, :Y]}},
      {:positive, {"ancestor", [:Y, :Z]}}
    ]
  )
  |> ExDatalog.materialize()

Knowledge.get(knowledge, "ancestor")
#=> MapSet.new([{:alice, :bob}, {:bob, :carol}, {:carol, :dave},
#=>             {:alice, :carol}, {:bob, :dave}, {:alice, :dave}])
```

### Shorthand rule notation

`add_rule/3` and `add_rule/4` use a tuple-based shorthand that follows
Prolog convention: uppercase atoms become variables, `:_` becomes a wildcard,
and lowercase atoms/other values become constants.

```elixir
# Base rule: ancestor(X,Y) :- parent(X,Y).
Program.add_rule(program, {"ancestor", [:X, :Y]}, [{:positive, {"parent", [:X, :Y]}}])

# With constraints — find high earners:
Program.add_rule(program, {"high_earner", [:X]}, [{:positive, {"income", [:X, :S]}}], [{:gt, :S, 100_000}])

# Negation — bachelors are males who are not married:
Program.add_rule(program, {"bachelor", [:X]}, [
  {:positive, {"male", [:X]}},
  {:negative, {"married", [:X, :_]}}
])
```

The struct-based `add_rule/2` with `Rule.new/3` remains available for
full control over term types.

### Arithmetic constraints

Compute derived values in rules. Find numbers and their doubles:

```elixir
{:ok, knowledge} =
  Program.new()
  |> Program.add_relation("number", [:integer])
  |> Program.add_relation("doubled", [:integer, :integer])
  |> Program.add_fact("number", [1])
  |> Program.add_fact("number", [2])
  |> Program.add_fact("number", [3])
  |> Program.add_rule(
    {"doubled", [:X, :Y]},
    [{:positive, {"number", [:X]}}],
    [{:add, :X, 2, :Y}]
  )
  |> ExDatalog.materialize()

Knowledge.get(knowledge, "doubled")
#=> MapSet.new([{1, 3}, {2, 4}, {3, 5}])
```

### Type predicates and membership

Filter bindings by Elixir type or list membership:

```elixir
# Keep only integer values from a mixed-type relation
Program.add_rule(program, {"int_value", [:N, :V]},
  [{:positive, {"value", [:N, :V]}}],
  [{:is_integer, :V}]
)

# Keep only "primary" colors
Program.add_rule(program, {"primary_color", [:X]},
  [{:positive, {"color", [:X]}}],
  [{:member, :X, [:red, :blue, :green]}]
)

# Keep only strings that start with "hel"
Program.add_rule(program, {"hello_word", [:X]},
  [{:positive, {"word", [:X]}}],
  [{:starts_with, :X, "hel"}]
)
```

### Aggregates

Group and reduce bindings with `count`, `sum`, `min`, `max`, `avg`, and `count_distinct`:

```elixir
defmodule DeptStats do
  use ExDatalog.Schema

  relation :emp do
    field(:name, :atom)
    field(:dept, :atom)
  end

  relation :dept_count do
    field(:dept, :atom)
    field(:n, :integer)
  end

  fact(emp(:alice, :eng))
  fact(emp(:bob, :eng))
  fact(emp(:carol, :sales))

  rule dept_count(D, N) do
    emp(E, D)
    count(E, N)
  end
end

{:ok, k} = DeptStats.materialize()
ExDatalog.Knowledge.get(k, "dept_count")
#=> MapSet.new([{:eng, 2}, {:sales, 1}])
```

### BEAM callback predicates

Call deterministic Elixir functions from rules:

```elixir
defmodule Gated do
  use ExDatalog.Schema

  relation :user do
    field(:name, :atom)
    field(:age, :integer)
  end

  relation :active_user do
    field(:name, :atom)
  end

  predicate(:adult?, AgeChecker, :adult?, [:integer], :boolean)

  fact(user(:alice, 30))
  fact(user(:bob, 12))

  rule active_user(U) do
    user(U, Age)
    adult?(Age)
  end
end

defmodule AgeChecker do
  def adult?(age), do: age >= 18
end

{:ok, k} = Gated.materialize()
ExDatalog.Knowledge.get(k, "active_user")
#=> MapSet.new([{:alice}])
```

Value-returning callbacks bind a result variable:

```elixir
predicate :length_of, StringLength, :compute, [:atom], :value
```

### Decimal values

Decimal facts keep exact identity. `1.0` and `1.00` are the same fact:

```elixir
alias ExDatalog.{Program, Knowledge}

{:ok, knowledge} =
  Program.new()
  |> Program.add_relation("price", [:decimal])
  |> Program.add_fact("price", [Decimal.new("10.00")])
  |> ExDatalog.materialize()

Knowledge.get(knowledge, "price")
#=> MapSet.new([{Decimal.new("10")}])
```

### Parameterized queries

`ExDatalog.query/4` binds parameters and returns a set of projected tuples:

```elixir
alias ExDatalog.{Program, Query, Atom, Term}

program =
  Program.new()
  |> Program.add_relation("parent", [:atom, :atom])
  |> Program.add_fact("parent", [:alice, :bob])

query =
  Query.new(
    params: [{"who", :atom}],
    find: ["Y"],
    body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
  )

ExDatalog.query(program, query, %{"who" => :alice})
#=> {:ok, MapSet.new([{:bob}])}
```

### Fail-closed evaluation

A timeout or iteration limit returns `{:error, error}` unless `on_incomplete: :partial` is set. A callback that raises is an error unless `callback_error: :filter` is set:

```elixir
ExDatalog.materialize(program, max_iterations: 1)
# incomplete evaluation => {:error, %ExDatalog.EvaluationError{}}

ExDatalog.materialize(program, callback_error: :filter)
# v0.6-style callback filtering; unsafe for negative authorization rules
```

### Magic sets (experimental)

Compute only facts relevant to a goal, instead of the full fixpoint:

```elixir
{:ok, k} = ExDatalog.materialize(program,
  strategy: :magic_sets,
  goal: {"ancestor", [:alice, :_]}
)
```

Unsupported programs (negation, aggregates) automatically fall back to
semi-naive evaluation.

### Negation

Use negative body atoms with stratified evaluation. Find people who are not parents:

```elixir
Program.add_rule(program, {"childless", [:X]}, [
  {:positive, {"person", [:X]}},
  {:negative, {"parent", [:X, :_]}}
])
```

### ETS backend

For workloads exceeding ~100K facts, use the ETS backend for off-heap storage
and reduced GC pressure:

```elixir
{:ok, knowledge} = ExDatalog.materialize(program, storage: ExDatalog.Storage.ETS)

# Or with options:
{:ok, knowledge} =
  ExDatalog.materialize(program,
    storage: ExDatalog.Storage.ETS,
    storage_opts: [access: :public, write_concurrency: true]
  )
```

### Provenance / explain

Record every derivation of each fact, with the grounded body facts it used:

```elixir
{:ok, knowledge} = ExDatalog.materialize(program, explain: true)

knowledge.provenance.fact_origins["ancestor"][{:alice, :bob}]
#=> [%{id: {0, [{"parent", {:alice, :bob}}]}, rule_id: 0, body: [{"parent", {:alice, :bob}}]}]

{:ok, tree} = ExDatalog.Explain.explain(knowledge, "ancestor", {:alice, :carol})
tree.grounds
#=> [{"parent", {:alice, :bob}}, {"ancestor", {:bob, :carol}}]

# Every derivation of a fact, one tree each:
{:ok, trees} = ExDatalog.Explain.explain_all(knowledge, "ancestor", {:alice, :carol})
```

A base fact's origin is `:base`. A fact reached again while its own tree is
being built appears as a node with `cycle: true`; that node is not a proof.

### Telemetry

ExDatalog emits `:telemetry` events at the start, end, and on exceptions
during materialization:

```elixir
:telemetry.attach("my-handler", [:ex_datalog, :materialize, :stop], &handle_stop/4, nil)

def handle_stop(_event, measurements, metadata, _config) do
  IO.puts("Query completed in #{measurements.duration} µs (#{measurements.iterations} iterations)")
  IO.puts("Storage backend: #{metadata.storage_type}")
end
```

## Architecture

```
ExDatalog.Program  (builder) / ExDatalog.Schema  (DSL)
         |
         v
ExDatalog.Validator  (structural + semantic + stratification)
         |
         v
ExDatalog.Compiler  (AST -> IR)
         |
         v
ExDatalog.Planner  (strategy, strata, joins)
         |
         v
ExDatalog.Engine  (behaviour)
         |
         v
ExDatalog.Engine.Naive  (semi-naive fixpoint / magic-sets)
         |
         v  uses
ExDatalog.Storage.Map | ExDatalog.Storage.ETS
         |
         v
ExDatalog.Knowledge
```

The `Storage` behaviour defines the contract for pluggable backends.
`Storage.Map` uses on-heap Maps and MapSets; `Storage.ETS` uses per-relation
ETS tables with wrapped-tuple keys for O(1) membership and correct set
semantics. Both guarantee deterministic output order from `stream/2`, so
identical programs produce identical results on either backend.

Constraint evaluation dispatches through `ExDatalog.Constraint.evaluate/3`,
which routes to the appropriate module (`Comparison`, `Arithmetic`, `Type`,
`StringPredicate`, `Membership`) based on the constraint's `op` field. The
evaluation context carries the storage backend's capabilities, enabling
future constraint types to inspect them.

## Storage backends

| Backend | Storage | Best for | Concurrent reads |
|---|---|---|---|
| `Storage.Map` | On-heap Maps/MapSets | <100K facts | No |
| `Storage.ETS` | Per-relation ETS tables | >100K facts, GC relief | Yes (with `access: :public`) |

Both backends produce **identical output** for the same program and facts.
The portability test suite verifies this for transitive closure, arithmetic,
comparison, negation, type predicates, string predicates, and membership
constraints.

See [docs/storage_backends.md](docs/storage_backends.md) for the full
backend contract, options, and capability model.

## Constraints

See [docs/constraints.md](docs/constraints.md) for the complete constraint
reference.

| Category | Ops | Binds result? |
|---|---|---|
| Comparison | `gt`, `lt`, `gte`, `lte`, `eq`, `neq` | No (filter) |
| Arithmetic | `add`, `sub`, `mul`, `div` | Yes |
| Type predicate | `type_integer`, `type_binary`, `type_atom` | No (filter) |
| String predicate | `starts_with`, `contains` | No (filter) |
| Membership | `member` | No (filter) |
| Aggregate | `count`, `sum`, `min`, `max`, `avg`, `count_distinct` | Yes (group-and-reduce) |

## Documentation

- [What is Datalog?](docs/what-is-datalog.md) — introduction, history, Prolog comparison, industry use cases, LLM integration
- [Constraints](docs/constraints.md) — constraint types, evaluation, and the dispatch model
- [Storage Backends](docs/storage_backends.md) — Map vs ETS, options, capabilities, determinism guarantee
- [Migration: Builder API → DSL](docs/migration_dsl.md) — migrate existing builder-API code to the Schema DSL
- [Migration: v0.4 → v0.5](docs/migration_v0.5.md) — aggregates, callbacks, magic sets, and planner changes
- [Migration: v0.5 → v0.6](docs/migration_v0.6.md) — provenance keeps every derivation, with grounded bodies
- [Migration: v0.6 → v0.7](docs/migration_v0.7.md) — fail-closed evaluation, types, Decimal, aggregates, and queries
- [DSL Articles](docs/articles/01_why_datalog_on_the_beam.md) — why Datalog on the BEAM, building the DSL, rules as macros, queries, negation, planning, aggregates, callbacks, magic sets
- [Quickstart Tutorial](livebooks/quickstart.livemd) — interactive Livebook walkthrough
- [DSL Tutorial](livebooks/ex_datalog_dsl.livemd) — interactive DSL walkthrough
- [Positions and P&L](livebooks/positions_pnl.livemd) — FIFO positions, Decimal P&L, and parameterized queries
- [Examples](livebooks/examples.livemd) — 10 realistic use cases (RBAC, supply chain, fraud detection, and more)
- [API reference](https://hexdocs.pm/ex_datalog) — full module and function documentation

Generate docs locally:

```
mix docs
```




## Further Reading on Datalog

Datalog sits at the intersection of databases, logic programming, graph reasoning, and knowledge systems.  
The following references are highly recommended for understanding both the theory and practice behind modern Datalog systems.

- [What is Datalog?](docs/what-is-datalog.md) — this project's in-depth guide
- [Souffle's Datalog Tutorial](https://souffle-lang.github.io/tutorial)
- [MICHELIN's introduction to Datalog](https://blogit.michelin.io/an-introduction-to-datalog/)
- [Philip Zucker's Detailed Tutorial](https://www.philipzucker.com/notes/Languages/datalog/)
### Modern Datalog Systems

- [DataScript](https://github.com/tonsky/datascript)
  - Immutable in-memory Datalog database for Clojure and JavaScript.
  - Excellent examples of practical Datalog query design.

- [XTDB](https://xtdb.com/)
  - Bitemporal document database with a powerful Datalog query engine.
  - Demonstrates how Datalog can power modern data-intensive systems.

- [Soufflé](https://souffle-lang.github.io/)
  - High-performance Datalog engine widely used in static analysis and security research.
  - Excellent resource for understanding scalable and compiled Datalog execution.

- [Differential Datalog (DDlog)](https://github.com/vmware-archive/differential-datalog)
  - Incremental and streaming-oriented Datalog system built on differential dataflow.
  - Useful for understanding reactive and continuously updated derived state.

---

### Foundational Theory

- [Stanford Datalog Notes](http://infolab.stanford.edu/~ullman/fcdb/aut07/slides/dlog.pdf)
  - Clear academic introduction to recursive query processing, semantics, and evaluation strategies.

- [Foundations of Databases — Abiteboul, Hull, Vianu](http://webdam.inria.fr/Alice/)
  - Classic database theory text covering relational algebra, recursion, logic, and Datalog semantics.

---

### Talks and Presentations

- [Rich Hickey — Datomic and Datalog Talks](https://www.youtube.com/results?search_query=rich+hickey+datalog+datomic)
  - Deep insights into immutable facts, identity, temporal data, and relational thinking.

- [XTDB Conference Talks](https://www.youtube.com/results?search_query=xtdb+datalog)
  - Practical production-oriented discussions around Datalog, event sourcing, and knowledge systems.

---



## Roadmap

### Released

| Version | Description |
|---|---|
| v0.3.0 | Tuple shorthand for rules (`add_rule/3`, `add_rule/4`), `Term.from/1`, `ExDatalog.Atom.from_tuple/1`, `Constraint.from_tuple/1`; renamed `Result` → `Knowledge`, `query` → `materialize` |
| v0.4.0 | Schema DSL (`use ExDatalog.Schema`), `relation`, `fact`, `rule`, `query` macros, `not_` negation, constraint DSL, post-materialization queries |
| v0.4.1 | DSL review fixes: correct uppercase-variable docs, clean aggregate error, query/find validation, unified `DSL.CompileError`, 792 tests |
| v0.5.0 | Aggregates (`count`/`sum`/`min`/`max`), BEAM callback predicates, query planner, magic sets (experimental), runtime facts API, 871 tests |
| v0.6.0 | Provenance keeps every derivation, with grounded bodies; `explain_all/3`; 881 tests |
| v0.7.0 | Fail-closed evaluation, enforced types, Decimal, multi-aggregates, parameterized queries, abduction feasibility prototype (not a public API), P&L Livebook; 1,339 tests |
| v0.7.1 | Livebook Hex installs and refreshed v0.7 outputs; 1,355 tests |

### Planned

Each release has one theme. Scope may change before a release ships.

| Version | Theme | Goal-directed reasoning additions |
|---|---|---|
| v0.7.2 | Abductive Reasoning | Missing facts, alternative hypotheses, minimal explanations |
| v0.8.0 | Performance and Planning | Prepared programs, indexed joins, reverse rule indexes |
| v0.8.1 | Efficient Goal-directed Reasoning | Tabled backward search, memoization, search pruning |
| v0.9.0 | Living Knowledge | Incremental evaluation, retraction, subscriptions |
| v0.9.1 | Active Knowledge Acquisition | Question ranking, conversational sessions, hypothesis invalidation |
| v1.0.0 | Production Reasoning | Stable APIs, correctness guarantees, bounded execution |

v0.7.2 also carries the work deferred from v0.7.0: the `:boolean`, `:date`,
`:datetime`, and `:float` types, and `import_rules`.

## License

MIT
