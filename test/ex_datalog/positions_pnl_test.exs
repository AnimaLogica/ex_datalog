Code.require_file("../../examples/positions_pnl.ex", __DIR__)

defmodule PositionsPnLTest do
  use ExUnit.Case, async: true

  alias ExDatalog.Knowledge

  defp golden do
    {PositionsPnL.golden_trades(), PositionsPnL.golden_marks(), PositionsPnL.golden_allocations()}
  end

  defp canon_row({book, inst, pos, cost, mkt, realized, unrealized, total}) do
    {book, inst, pos, cost, mkt, realized, unrealized, total}
  end

  defp datalog_instruments(knowledge) do
    knowledge
    |> Knowledge.get("instrument_pnl")
    |> MapSet.new(&canon_row/1)
  end

  defp reference_instruments(result) do
    MapSet.new(result.instruments, fn row ->
      {row.book, row.instrument, row.position, row.remaining_cost, row.market_value, row.realized,
       row.unrealized, row.total}
    end)
  end

  test "golden FIFO table matches the independent reference" do
    {trades, marks, allocations} = golden()
    assert allocations == PositionsPnL.allocate_fifo(trades)

    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)

    assert datalog_instruments(knowledge) == reference_instruments(reference)

    assert MapSet.member?(
             datalog_instruments(knowledge),
             {:alpha, :xyz, PositionsPnL.d("30"), PositionsPnL.d("360"), PositionsPnL.d("420"),
              PositionsPnL.d("560"), PositionsPnL.d("60"), PositionsPnL.d("620")}
           )

    assert MapSet.member?(
             datalog_instruments(knowledge),
             {:alpha, :abc, PositionsPnL.d("10"), PositionsPnL.d("200"), PositionsPnL.d("180"),
              PositionsPnL.d("0"), PositionsPnL.d("-20"), PositionsPnL.d("-20")}
           )

    assert MapSet.member?(
             datalog_instruments(knowledge),
             {:beta, :xyz, PositionsPnL.d("5"), PositionsPnL.d("55"), PositionsPnL.d("70"),
              PositionsPnL.d("0"), PositionsPnL.d("15"), PositionsPnL.d("15")}
           )

    assert PositionsPnL.book_totals(knowledge)[:alpha] == PositionsPnL.d("600")
    assert PositionsPnL.book_totals(knowledge)[:beta] == PositionsPnL.d("15")
    assert reference.books[:alpha] == PositionsPnL.d("600")
  end

  test "mark change updates unrealized P&L only" do
    {trades, _marks, allocations} = golden()
    marks = [{:xyz, Decimal.new("13.00")}, {:abc, Decimal.new("18.00")}]
    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)

    assert datalog_instruments(knowledge) == reference_instruments(reference)
    assert PositionsPnL.book_totals(knowledge)[:alpha] == PositionsPnL.d("570")
    assert PositionsPnL.book_totals(knowledge)[:beta] == PositionsPnL.d("10")
  end

  test "corrected T3 price rematerializes a new snapshot" do
    {trades, marks, allocations} = golden()

    trades =
      Enum.map(trades, fn
        {:t3, book, inst, side, qty, _price, seq} ->
          {:t3, book, inst, side, qty, Decimal.new("14.50"), seq}

        other ->
          other
      end)

    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)
    assert datalog_instruments(knowledge) == reference_instruments(reference)
    assert PositionsPnL.book_totals(knowledge)[:alpha] == PositionsPnL.d("540")
  end

  test "closing the remaining 30 shares keeps realized P&L" do
    {trades, marks, allocations} = golden()

    trades = trades ++ [{:t6, :alpha, :xyz, :sell, Decimal.new("30"), Decimal.new("14.00"), 6}]
    allocations = allocations ++ [{:t6, :t2, Decimal.new("30")}]

    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)
    assert datalog_instruments(knowledge) == reference_instruments(reference)

    assert MapSet.member?(
             datalog_instruments(knowledge),
             {:alpha, :xyz, PositionsPnL.d("0"), PositionsPnL.d("0"), PositionsPnL.d("0"),
              PositionsPnL.d("620"), PositionsPnL.d("0"), PositionsPnL.d("620")}
           )

    assert PositionsPnL.book_totals(knowledge)[:alpha] == PositionsPnL.d("600")
  end

  test "missing mark is unpriced and book total is incomplete" do
    {trades, _marks, allocations} = golden()
    marks = [{:abc, Decimal.new("18.00")}]
    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)

    assert MapSet.member?(Knowledge.get(knowledge, "unpriced"), {:alpha, :xyz})
    assert MapSet.member?(Knowledge.get(knowledge, "unpriced"), {:beta, :xyz})
    refute Map.has_key?(PositionsPnL.book_totals(knowledge), :alpha)
    assert reference.books[:alpha] == :incomplete
  end

  test "fractional prices stay exact" do
    trades = [
      {:t1, :alpha, :xyz, :buy, Decimal.new("1.5"), Decimal.new("10.25"), 1},
      {:t2, :alpha, :xyz, :sell, Decimal.new("0.5"), Decimal.new("11.75"), 2}
    ]

    marks = [{:xyz, Decimal.new("12.50")}]
    allocations = PositionsPnL.allocate_fifo(trades)
    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)
    assert datalog_instruments(knowledge) == reference_instruments(reference)
  end

  test "an unpriced book other than Alpha is incomplete" do
    trades = [
      {:t1, :gamma, :abc, :buy, Decimal.new("4"), Decimal.new("9.00"), 1}
    ]

    marks = []
    allocations = []
    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
    reference = PositionsPnL.reference(trades, marks, allocations)

    assert MapSet.member?(Knowledge.get(knowledge, "unpriced"), {:gamma, :abc})
    refute Map.has_key?(PositionsPnL.book_totals(knowledge), :gamma)
    assert reference.books[:gamma] == :incomplete
  end

  test "business-key validation rejects conflicting duplicates, oversells, and bad marks" do
    {trades, marks, allocations} = golden()

    conflict = [{:t1, :alpha, :xyz, :buy, Decimal.new("100"), Decimal.new("11.00"), 1} | trades]
    assert {:error, :duplicate_trade_id} = PositionsPnL.validate(conflict, marks, allocations)

    exact = [hd(trades) | trades]
    assert {:ok, _} = PositionsPnL.validate(exact, marks, allocations)

    oversell = allocations ++ [{:t3, :t2, Decimal.new("40")}]
    assert {:error, :oversell} = PositionsPnL.validate(trades, marks, oversell)

    dup_marks = marks ++ [{:xyz, Decimal.new("15.00")}]
    assert {:error, :duplicate_mark} = PositionsPnL.validate(trades, dup_marks, allocations)
  end

  test "out-of-order input and FIFO ties stay deterministic" do
    {trades, marks, allocations} = golden()
    shuffled = Enum.reverse(trades)
    {:ok, knowledge} = PositionsPnL.materialize(shuffled, marks, allocations)
    assert PositionsPnL.book_totals(knowledge)[:alpha] == PositionsPnL.d("600")

    tied = [
      {:a, :alpha, :xyz, :buy, Decimal.new("10"), Decimal.new("10.00"), 1},
      {:b, :alpha, :xyz, :buy, Decimal.new("10"), Decimal.new("11.00"), 1},
      {:c, :alpha, :xyz, :sell, Decimal.new("10"), Decimal.new("12.00"), 2}
    ]

    assert PositionsPnL.allocate_fifo(tied) == [{:c, :a, Decimal.new("10")}]
  end

  test "parameterized query and explanation" do
    {trades, marks, allocations} = golden()
    {:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations, explain: true)

    assert {:ok, rows} =
             PositionsPnL.Rules.query(:positions_above, knowledge, %{
               book: :alpha,
               threshold: Decimal.new("0")
             })

    assert MapSet.member?(rows, {:xyz, PositionsPnL.d("30"), PositionsPnL.d("620")})

    assert {:ok, explanation} =
             ExDatalog.Explain.explain(
               knowledge,
               "realized_contrib",
               {:t3, :t1, :alpha, :xyz, PositionsPnL.d("500")}
             )

    assert explanation.rule_id != nil
    assert {"lot_allocation", {:t3, :t1, PositionsPnL.d("100")}} in explanation.grounds

    assert {"sell", {:t3, :alpha, :xyz, PositionsPnL.d("120"), PositionsPnL.d("15")}} in explanation.grounds

    assert {"buy", {:t1, :alpha, :xyz, PositionsPnL.d("100"), PositionsPnL.d("10")}} in explanation.grounds
  end

  test "Livebook rules match the example source" do
    example = File.read!(Path.expand("../../examples/positions_pnl.ex", __DIR__))
    livebook = File.read!(Path.expand("../../livebooks/positions_pnl.livemd", __DIR__))

    start =
      example
      |> String.split("defmodule Rules do")
      |> Enum.at(1)
      |> String.split("\n  end\n\n  @golden_trades")
      |> hd()

    assert livebook =~ "defmodule PositionsPnL.Rules do"
    assert livebook =~ "rule remaining_lot(BuyId, Book, Inst, Rem, Price)"
    assert livebook =~ "query :positions_above, book: :atom, threshold: :decimal"

    normalize = fn text ->
      text
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n")
    end

    example_rules = normalize.(start)

    livebook_rules =
      livebook
      |> String.split("defmodule PositionsPnL.Rules do")
      |> Enum.at(1)
      |> String.split("\n```")
      |> hd()
      |> normalize.()
      |> String.replace_suffix("\nend", "")

    assert livebook_rules == example_rules
  end

  test "extracted golden script agrees with the fixture" do
    script = Path.expand("../../examples/positions_pnl_check.exs", __DIR__)
    {output, status} = System.cmd("mix", ["run", script], stderr_to_stdout: true)
    assert status == 0, output
    assert output =~ "golden ok"
  end
end
