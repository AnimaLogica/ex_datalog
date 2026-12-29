defmodule ExDatalog.Explain do
  @moduledoc """
  Derivation tree explanation for Datalog knowledge.

  When a program is materialized with `explain: true`, the knowledge base includes provenance
  data recording which rule derived each fact. This module reconstructs the
  derivation tree from that provenance data.

  A derivation tree node is either `:base_fact` (for EDB facts) or a
  `%Node{}` struct containing the fact, the rule that derived it, and
  child nodes for each body atom that contributed.

  ## Provenance semantics

  A base fact is `:base`. A derived fact is a list of derivations. Each
  derivation records the rule id and the grounded positive body atoms of
  that firing. `explain/3` returns the first derivation. `explain_all/3`
  returns every one. A fact that is reached again while its own derivation
  is being built is a cycle node: `cycle` is true, `rule_id` is nil, and
  `children` is empty. That node is not a base proof.

  Below the fact being explained, each derived body fact is expanded through
  its first recorded derivation. The first derivation is the one from the
  earliest iteration, so it never depends on a fact derived after it.

  ## Usage

      {:ok, knowledge} = ExDatalog.materialize(program, explain: true)
      {:ok, tree} = ExDatalog.Explain.explain(knowledge, "ancestor", {:alice, :carol})

  The tree shows how the fact was derived, recursively expanding each derived
  body atom back to its own derivation. EDB facts terminate as `:base_fact`.
  """

  alias ExDatalog.Knowledge

  defmodule Node do
    @moduledoc """
    A node in a derivation tree representing a rule-derived fact.

    ## Fields

    - `fact` — the derived tuple.
    - `rule_id` — which rule produced this fact, or nil for a cycle.
    - `children` — one entry per grounded positive body atom. A base atom
      is `:base_fact`. A derived atom is a node. Negative atoms and
      constraints do not appear.
    - `grounds` — `{relation, tuple}` for each positive body atom, in order.
    - `id` — `{relation, tuple}`. Two nodes with the same id are the same fact.
    - `cycle` — true when this node is a repeated fact, not a proof.
    - `missing` — true when the provenance has no origin for this body fact.
      The engine records an origin for every fact it stores, so this only
      happens when the provenance was built or edited by hand. The node is
      not a proof.
    """

    @enforce_keys [:fact, :children]
    defstruct [
      :fact,
      :rule_id,
      :children,
      :id,
      cycle: false,
      missing: false,
      grounds: [],
      aggregate: nil
    ]

    @type t :: %__MODULE__{
            fact: tuple(),
            rule_id: non_neg_integer() | nil,
            children: [ExDatalog.Explain.derivation()],
            id: {String.t(), tuple()} | nil,
            cycle: boolean(),
            missing: boolean(),
            grounds: [{String.t(), tuple()}],
            aggregate: map() | nil
          }
  end

  @type derivation :: :base_fact | Node.t()

  @doc """
  Returns the derivation tree for a specific fact in the result.

  Requires the result to have been produced with `explain: true`.
  Returns `{:error, :no_provenance}` if provenance tracking was not enabled,
  `{:error, :not_found}` if the fact is not in the result, or `{:ok, tree}`
  with the derivation tree.

  ## Examples

      iex> alias ExDatalog.{Program, Rule, Atom, Term, Explain}
      iex> program =
      ...>   Program.new()
      ...>   |> Program.add_relation("parent", [:atom, :atom])
      ...>   |> Program.add_relation("ancestor", [:atom, :atom])
      ...>   |> Program.add_fact("parent", [:alice, :bob])
      ...>   |> Program.add_rule(
      ...>     Rule.new(
      ...>       Atom.new("ancestor", [Term.var("X"), Term.var("Y")]),
      ...>       [{:positive, Atom.new("parent", [Term.var("X"), Term.var("Y")])}]
      ...>     )
      ...>   )
      iex> {:ok, knowledge} = ExDatalog.materialize(program, explain: true)
      iex> {:ok, tree} = Explain.explain(knowledge, "ancestor", {:alice, :bob})
      iex> tree.rule_id
      0
  """
  @spec explain(Knowledge.t(), String.t(), tuple()) ::
          {:ok, derivation()} | {:error, :no_provenance | :not_found}
  def explain(%Knowledge{provenance: nil}, _relation, _tuple) do
    {:error, :no_provenance}
  end

  def explain(%Knowledge{provenance: provenance} = knowledge, relation, tuple) do
    key = {relation, tuple}
    internal = Map.get(knowledge, :internal_relations) || MapSet.new()

    case origin(provenance.fact_origins, key) do
      nil ->
        {:error, :not_found}

      :base ->
        {:ok, :base_fact}

      [first | _] ->
        {:ok, derivation_node(first, key, provenance.fact_origins, %{key => true}, internal)}
    end
  end

  @doc """
  Returns every derivation of one fact.

  A base fact is `[:base_fact]`. A derived fact is one node per firing, in
  the order the engine recorded them. Below the top level, each body fact
  is expanded through its first derivation only, so the cost is linear in
  the size of the tree, not in the number of derivations.
  """
  @spec explain_all(Knowledge.t(), String.t(), tuple()) ::
          {:ok, [derivation()]} | {:error, :no_provenance | :not_found}
  def explain_all(%Knowledge{provenance: nil}, _relation, _tuple) do
    {:error, :no_provenance}
  end

  def explain_all(%Knowledge{provenance: provenance} = knowledge, relation, tuple) do
    key = {relation, tuple}
    origins = provenance.fact_origins
    internal = Map.get(knowledge, :internal_relations) || MapSet.new()

    case origin(origins, key) do
      nil ->
        {:error, :not_found}

      :base ->
        {:ok, [:base_fact]}

      derivations when is_list(derivations) ->
        visited = %{key => true}
        {:ok, Enum.map(derivations, &derivation_node(&1, key, origins, visited, internal))}
    end
  end

  defp origin(origins, {relation, tuple}) do
    origins |> Map.get(relation, %{}) |> Map.get(tuple)
  end

  defp derivation_node(derivation, {_relation, tuple} = key, origins, visited, internal) do
    body = Enum.reject(derivation.body, fn {rel, _} -> MapSet.member?(internal, rel) end)

    %Node{
      fact: tuple,
      rule_id: derivation.rule_id,
      children: Enum.map(body, &body_child(&1, origins, visited, internal)),
      grounds: body,
      id: key,
      cycle: false,
      aggregate: Map.get(derivation, :aggregate)
    }
  end

  # A body fact is expanded through its first derivation only. `visited`
  # holds the facts on the path from the root, so a repeat is a cycle.
  defp body_child({_relation, tuple} = key, origins, visited, internal) do
    if Map.has_key?(visited, key) do
      %Node{fact: tuple, rule_id: nil, children: [], id: key, cycle: true}
    else
      case origin(origins, key) do
        :base ->
          :base_fact

        [first | _] ->
          derivation_node(first, key, origins, Map.put(visited, key, true), internal)

        nil ->
          %Node{fact: tuple, rule_id: nil, children: [], id: key, missing: true}
      end
    end
  end
end
