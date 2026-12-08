# Migrating from v0.5 to v0.6

ExDatalog v0.6.0 changes how provenance is stored and explained. The derived
facts themselves are unchanged. Programs that never pass `explain: true` need
no changes.

## Backward compatibility

`explain: false` is still the default, and it still stores no provenance.
Relation contents, rule evaluation, and the DSL are unchanged.

The break is only for code that reads `provenance.fact_origins` or walks an
`Explain.Node` produced with `explain: true`.

## Fact origins

In v0.5 a derived tuple mapped to one rule id, and the last rule to write that
fact won. In v0.6 it maps to a list of derivations. Each derivation is
`%{id: {rule_id, body}, rule_id: rule_id, body: body}`. `body` is the grounded
positive atoms of that firing, `{relation, tuple}`, in source order. Base
facts stay `:base`. Aggregate facts have an empty body.

Before:

```elixir
knowledge.provenance.fact_origins["path"][{:a, :b}]
#=> 0
```

After:

```elixir
knowledge.provenance.fact_origins["path"][{:a, :b}]
#=> [%{id: {0, [{"edge", {:a, :b}}]}, rule_id: 0, body: [{"edge", {:a, :b}}]}]
```

## Explain

`ExDatalog.Explain.explain/3` returns the first recorded derivation.
`explain_all/3` returns one tree per derivation. A base fact is still
`{:ok, :base_fact}` from `explain/3`, and `{:ok, [:base_fact]}` from
`explain_all/3`.

A node's `children` line up with `grounds`: one entry per grounded positive
body atom. They are no longer every tuple of the body relation. Negative
atoms and constraints are still omitted.

`Explain.Node` adds:

- `grounds` — `{relation, tuple}` for each positive body atom, in order
- `id` — `{relation, tuple}`
- `cycle` — true when this fact was met again while its own tree was being
  built. `rule_id` is nil and `children` is empty. The node is not a proof.
- `missing` — true when the provenance has no origin for a body fact.
  `rule_id` is nil. The engine records an origin for every fact it stores, so
  this only happens when provenance was built or edited by hand.
