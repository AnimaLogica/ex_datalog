# Goal-directed reasoning

This note records the v0.7.0 abduction spike. It is not a public solver and
it is not a supported API.

## What the spike does

`ExDatalog.AbductionSpike` searches for subset-minimal sets of missing
ground facts that would make a ground goal true. The caller supplies a
finite typed universe of abducible EDB facts, optional confirmed facts, and
optional rejected facts. Each candidate set is checked by ordinary
`materialize/2`. The source program is not mutated.

The golden conversational fixture is eligibility for Alice:

- `eligible(P) :- identity_verified(P), residency_verified(P), income_verified(P)`
- `eligible(P) :- identity_verified(P), residency_verified(P), guarantor_verified(P)`
- known fact: `identity_verified(alice)`

With only identity known, the minimal missing sets are
`{residency, income}` and `{residency, guarantor}`. A shared-premise ranking
puts `residency_verified(alice)` first. That ranking is a deterministic
heuristic, not an optimal question policy.

## Supported fragment

The spike accepts finite positive rules without negation, aggregates, or
callbacks. A derived predicate cannot be hypothesized. A candidate outside
the declared relation arity is rejected. Confirmed and rejected evidence
for the same fact is an input error. Absence of an open abducible is
unknown, not false. Ordinary Datalog negation is unchanged and is outside
this fragment.

A cycle with no base case cannot justify itself. Because derived predicates
cannot be abduced, `path(a, b)` stays impossible unless a permitted EDB
fact can derive it.

## Completeness and budgets

Search enumerates the power set of the unused candidate universe, so it is
complete for the declared finite domain when it finishes. `max_candidates`,
`max_expansions`, and a zero budget can stop the search. An incomplete
result may contain some hypotheses, but it does not certify impossibility.
The spike has no overall wall-clock deadline. A long search runs until those
budgets stop it.

The exhaustive enumerator is also the oracle for these tiny fixtures. Every
returned set is rechecked by forward materialization and by deleting each
member.

## Rule identifiers

`IR.Stratum.rule_ids` previously stored insertion indexes from before the
compiler sorted rules by stratum. Evaluation used `IR.Rule.stratum`, so
answers stayed correct, but the stratum lists did not match compiled ids
when a higher-stratum rule was added first. The compiler now remaps those
ids after sorting. Magic-set rewriting still allocates new supplementary
rule ids; consumers should treat rewritten ids as local to that IR.

## Complexity and failure modes

Subset enumeration is exponential in the candidate count. Unsupported
rules, contradictory evidence, non-ground goals, and callback or
incomplete materialization are errors or explicit unsupported results.
They are not treated as proof that a goal is impossible.

## v0.7.2 handoff

A production bounded `abduce` / `why_not` API belongs in v0.7.2: missing
facts, alternative hypotheses, and minimal explanations, with certified
completeness flags and a documented result type. v0.7.1 does not ship
that API. Later releases build on it:

- v0.8.0 adds prepared programs, indexed joins, and reverse rule indexes.
- v0.8.1 adds tabled backward search, memoization, and search pruning.
- v0.9.0 adds incremental evaluation, retraction, and subscriptions.
- v0.9.1 adds question ranking, conversational sessions, and hypothesis
  invalidation.

This release does not ship those APIs.
