defmodule ExDatalog.Validator.Error do
  @moduledoc """
  Structured validation error types for ExDatalog programs.

  Every error is a `%ExDatalog.Validator.Error{}` struct with:

  - `kind` — a machine-readable atom identifying the error category.
  - `context` — a map with error-specific context (relation, variable, rule index, etc.).
  - `message` — a human-readable description.

  ## Error Kinds

  | Kind | Phase | Description |
  |---|---|---|
  | `:arity_mismatch` | 1 | Fact or atom term count differs from relation arity |
  | `:undefined_relation` | 1 | Reference to a relation not declared in the program |
  | `:invalid_term` | 1 | A term is not a valid `ExDatalog.Term.t()` |
  | `:duplicate_relation` | 1 | A relation is declared more than once |
  | `:unsafe_variable` | 2 | A head variable does not appear in any positive body atom |
  | `:range_restriction` | 2 | A variable in a constraint is not bound by positive body atoms |
  | `:unstratified_negation` | 2 | A negative edge appears in a dependency cycle |
  | `:unbound_constraint_variable` | 2 | A constraint references a variable not yet bound |
  | `:invalid_body_literal` | 1 | A body literal is not `{:positive, atom}` or `{:negative, atom}` |
  | `:multiple_aggregates` | 2 | Unused since v0.7; several aggregates in one rule are allowed |
  | `:aggregate_in_recursion` | 2 | An aggregate appears in a self-recursive rule |
  | `:unstratified_aggregate` | 2 | An aggregate's input relation is not in a strictly lower stratum |
  | `:invalid_callback` | 2 | A callback references a missing module/function or wrong arity, or declares the wrong number of argument types |
  | `:invalid_type` | 1 | A relation declares an unsupported type name |
  | `:type_mismatch` | 1 | A fact, constant, or variable disagrees with a declared column type |
  | `:aggregate_output_bound` | 2 | An aggregate output is already bound or repeated |
  | `:aggregate_dependency` | 2 | An aggregate or constraint reads another aggregate's output |
  | `:invalid_group_by` | 2 | `group_by` does not match the non-aggregate head variables |

  ## Examples

      iex> ExDatalog.Validator.Error.new(:undefined_relation, %{relation: "parent", rule_index: 0}, "rule 0 references undefined relation \\"parent\\"")
      %ExDatalog.Validator.Error{
        kind: :undefined_relation,
        context: %{relation: "parent", rule_index: 0},
        message: "rule 0 references undefined relation \\"parent\\""
      }

  """

  @type kind ::
          :arity_mismatch
          | :undefined_relation
          | :invalid_term
          | :duplicate_relation
          | :unsafe_variable
          | :range_restriction
          | :unstratified_negation
          | :unbound_constraint_variable
          | :invalid_body_literal
          | :wildcard_in_head
          | :multiple_aggregates
          | :aggregate_in_recursion
          | :unstratified_aggregate
          | :invalid_callback
          | :invalid_type
          | :type_mismatch
          | :aggregate_output_bound
          | :aggregate_dependency
          | :invalid_group_by

  @type t :: %__MODULE__{
          kind: kind(),
          context: map(),
          message: String.t()
        }

  defstruct [:kind, :context, :message]

  @doc """
  Constructs a new validation error.

  ## Examples

      iex> ExDatalog.Validator.Error.new(:arity_mismatch, %{relation: "parent", expected: 2, got: 1}, "arity mismatch")
      %ExDatalog.Validator.Error{
        kind: :arity_mismatch,
        context: %{relation: "parent", expected: 2, got: 1},
        message: "arity mismatch"
      }

  """
  @spec new(kind(), map(), String.t()) :: t()
  def new(kind, context, message)
      when is_atom(kind) and is_map(context) and is_binary(message) do
    %__MODULE__{kind: kind, context: context, message: message}
  end
end
