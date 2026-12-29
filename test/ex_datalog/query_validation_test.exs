defmodule ExDatalog.QueryValidationTest do
  use ExUnit.Case, async: true
  alias ExDatalog.{Atom, Callback, EvaluationError, Program, Query, Term}

  defmodule Callbacks do
    def same(x), do: x
  end

  test "binding a query without its declared parameters is an error" do
    query =
      Query.new(
        params: ["who", {"limit", :integer}],
        find: ["Y"],
        body: [
          {:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])},
          {:callback, Callback.new(Callbacks, :same, [Term.var("Y")], Term.var("Y"))}
        ],
        constraints: []
      )

    assert {:error,
            %EvaluationError{reason: :invalid_query, detail: {:unused_parameter, ["limit"]}}} =
             Query.bind(query, %{"who" => :alice})
  end

  test "a zero-column query is rejected" do
    zero = Query.new(find: [], body: [{:positive, Atom.new("parent", [Term.var("X")])}])
    assert {:error, %EvaluationError{detail: :zero_column_query}} = Query.validate(zero)
  end

  test "an unused declared parameter is rejected" do
    unused =
      Query.new(
        params: [{"who", :atom}, {"extra", :atom}],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:error, %EvaluationError{detail: {:unused_parameter, ["extra"]}}} =
             Query.validate(unused)
  end

  test "duplicate parameter names are rejected" do
    duplicate =
      Query.new(
        params: [{"who", :atom}, {"who", :atom}],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:error, %EvaluationError{detail: :duplicate_parameter}} = Query.validate(duplicate)
  end

  test "a bound parameterized query returns matching rows" do
    program =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_fact("parent", [:alice, :bob])

    ok_query =
      Query.new(
        params: [who: :atom],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:ok, rows} = ExDatalog.query(program, ok_query, %{who: :alice})
    assert rows == MapSet.new([{:bob}])
  end

  test "a non-string non-atom parameter key is rejected" do
    program =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_fact("parent", [:alice, :bob])

    ok_query =
      Query.new(
        params: [who: :atom],
        find: ["Y"],
        body: [{:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])}]
      )

    assert {:error, %EvaluationError{reason: :invalid_parameters, detail: :invalid_parameter_key}} =
             ExDatalog.query(program, ok_query, %{1 => :alice})
  end

  test "a query callback that rebinds the same value keeps the row" do
    program =
      Program.new()
      |> Program.add_relation("parent", [:atom, :atom])
      |> Program.add_fact("parent", [:alice, :bob])

    callback_query =
      Query.new(
        params: [{"who", :atom}],
        find: ["Y"],
        body: [
          {:positive, Atom.new("parent", [{:param, "who"}, Term.var("Y")])},
          {:callback, Callback.new(Callbacks, :same, [Term.var("Y")], Term.var("Y"))}
        ]
      )

    assert {:ok, callback_rows} = ExDatalog.query(program, callback_query, %{"who" => :alice})
    assert callback_rows == MapSet.new([{:bob}])
  end
end
