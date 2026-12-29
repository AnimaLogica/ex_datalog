alias ExDatalog
alias ExDatalog.{Atom, Constraint, Program, Query, Rule, Term}

Code.require_file("../examples/positions_pnl.ex", __DIR__)

integer_program =
  Program.new()
  |> Program.add_relation("edge", [:atom, :atom])
  |> Program.add_relation("path", [:atom, :atom])
  |> then(fn program ->
    Enum.reduce(1..40, program, fn i, acc ->
      Program.add_fact(acc, "edge", [String.to_atom("n#{i}"), String.to_atom("n#{i + 1}")])
    end)
  end)
  |> Program.add_rule(
    Rule.new(
      Atom.new("path", [Term.var("X"), Term.var("Y")]),
      [{:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])}]
    )
  )
  |> Program.add_rule(
    Rule.new(
      Atom.new("path", [Term.var("X"), Term.var("Z")]),
      [
        {:positive, Atom.new("edge", [Term.var("X"), Term.var("Y")])},
        {:positive, Atom.new("path", [Term.var("Y"), Term.var("Z")])}
      ]
    )
  )

decimal_program =
  Program.new()
  |> Program.add_relation("n", [:decimal])
  |> Program.add_relation("sum", [:decimal])
  |> Program.add_fact("n", [Decimal.new("0.1")])
  |> Program.add_fact("n", [Decimal.new("0.2")])
  |> Program.add_rule(
    Rule.new(
      Atom.new("sum", [Term.var("S")]),
      [{:positive, Atom.new("n", [Term.var("X")])}],
      [Constraint.sum(Term.var("X"), Term.var("S"))]
    )
  )

multi_agg =
  Program.new()
  |> Program.add_relation("trade", [:atom, :decimal])
  |> Program.add_relation("summary", [:atom, :integer, :decimal])
  |> Program.add_fact("trade", [:a, Decimal.new("10.00")])
  |> Program.add_fact("trade", [:a, Decimal.new("10.0")])
  |> Program.add_fact("trade", [:b, Decimal.new("3")])
  |> Program.add_rule(
    Rule.new(
      Atom.new("summary", [Term.var("D"), Term.var("N"), Term.var("S")]),
      [{:positive, Atom.new("trade", [Term.var("D"), Term.var("A")])}],
      [
        Constraint.count(Term.var("A"), Term.var("N")),
        Constraint.sum(Term.var("A"), Term.var("S"))
      ]
    )
  )

wildcard_program =
  Enum.reduce(
    1..700,
    Program.new()
    |> Program.add_relation("item", [:integer, :atom])
    |> Program.add_relation("seen", [:atom]),
    fn i, acc ->
      Program.add_fact(acc, "item", [i, :a])
    end
  )
  |> Program.add_rule(
    Rule.new(
      Atom.new("seen", [Term.var("D")]),
      [{:positive, Atom.new("item", [:wildcard, Term.var("D")])}]
    )
  )

separate_aggs =
  Program.new()
  |> Program.add_relation("trade", [:atom, :decimal])
  |> Program.add_relation("counts", [:atom, :integer])
  |> Program.add_relation("sums", [:atom, :decimal])
  |> Program.add_fact("trade", [:a, Decimal.new("10.00")])
  |> Program.add_fact("trade", [:a, Decimal.new("10.0")])
  |> Program.add_fact("trade", [:b, Decimal.new("3")])
  |> Program.add_rule(
    Rule.new(
      Atom.new("counts", [Term.var("D"), Term.var("N")]),
      [{:positive, Atom.new("trade", [Term.var("D"), Term.var("A")])}],
      [Constraint.count(Term.var("A"), Term.var("N"))]
    )
  )
  |> Program.add_rule(
    Rule.new(
      Atom.new("sums", [Term.var("D"), Term.var("S")]),
      [{:positive, Atom.new("trade", [Term.var("D"), Term.var("A")])}],
      [Constraint.sum(Term.var("A"), Term.var("S"))]
    )
  )

{:ok, integer_knowledge} = ExDatalog.materialize(integer_program)

query =
  Query.new(
    params: [{"start", :atom}],
    find: ["Y"],
    body: [{:positive, Atom.new("path", [{:param, "start"}, Term.var("Y")])}]
  )

finance_trades = PositionsPnL.golden_trades()
finance_marks = PositionsPnL.golden_marks()
finance_allocs = PositionsPnL.golden_allocations()

# 10 books, 5 instruments, 6 trades each: 300 trades and 150 allocations.
desk_trades =
  for book <- 1..10, instrument <- 1..5, n <- 1..6 do
    side = if n <= 3, do: :buy, else: :sell
    id = String.to_atom("t#{book}_#{instrument}_#{n}")

    PositionsPnL.trade_tuple(
      {id, :"book#{book}", :"inst#{instrument}", side, "10", "#{100 + n}.25", n}
    )
  end

desk_marks = for instrument <- 1..5, do: {:"inst#{instrument}", Decimal.new("104.5")}
desk_allocs = PositionsPnL.allocate_fifo(desk_trades)

Benchee.run(
  %{
    "integer_path" => fn -> {:ok, _} = ExDatalog.materialize(integer_program) end,
    "integer_path_explain" => fn ->
      {:ok, _} = ExDatalog.materialize(integer_program, explain: true)
    end,
    "decimal_sum" => fn -> {:ok, _} = ExDatalog.materialize(decimal_program) end,
    "multi_aggregate" => fn -> {:ok, _} = ExDatalog.materialize(multi_agg) end,
    "separate_aggregates" => fn -> {:ok, _} = ExDatalog.materialize(separate_aggs) end,
    "wildcard_scan" => fn -> {:ok, _} = ExDatalog.materialize(wildcard_program) end,
    "query_snapshot" => fn ->
      {:ok, _} = ExDatalog.query(integer_knowledge, query, %{start: :n1})
    end,
    "finance_golden" => fn ->
      {:ok, _} = PositionsPnL.materialize(finance_trades, finance_marks, finance_allocs)
    end,
    "finance_desk" => fn ->
      {:ok, _} = PositionsPnL.materialize(desk_trades, desk_marks, desk_allocs)
    end
  },
  warmup: 2,
  time: 10,
  memory_time: 2,
  formatters: [{Benchee.Formatters.Console, comparison: true}],
  print: [fast_warning: false]
)
