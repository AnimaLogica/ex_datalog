defmodule PositionsPnL do
  @moduledoc """
  Positions, realized P&L, and unrealized P&L for the v0.7 Livebook.

  Long-only, one currency, no fees or corporate actions. Lot order comes
  from explicit `lot_allocation` facts, not from insertion order. A missing
  mark produces an unpriced result rather than a zero valuation.
  """

  alias ExDatalog.{Knowledge, Program}

  defmodule Rules do
    use ExDatalog.Schema

    relation :trade do
      field(:trade_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:side, :atom)
      field(:quantity, :decimal)
      field(:price, :decimal)
      field(:sequence, :integer)
    end

    relation :mark do
      field(:instrument, :atom)
      field(:price, :decimal)
    end

    relation :lot_allocation do
      field(:sell_id, :atom)
      field(:buy_id, :atom)
      field(:quantity, :decimal)
    end

    relation :buy do
      field(:trade_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:quantity, :decimal)
      field(:price, :decimal)
    end

    relation :sell do
      field(:trade_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:quantity, :decimal)
      field(:price, :decimal)
    end

    relation :instrument_key do
      field(:book, :atom)
      field(:instrument, :atom)
    end

    relation :allocated_buy do
      field(:buy_id, :atom)
    end

    relation :allocated_qty do
      field(:buy_id, :atom)
      field(:quantity, :decimal)
    end

    relation :remaining_lot do
      field(:buy_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:quantity, :decimal)
      field(:price, :decimal)
    end

    relation :realized_contrib do
      field(:sell_id, :atom)
      field(:buy_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:pnl, :decimal)
    end

    relation :realized_any do
      field(:book, :atom)
      field(:instrument, :atom)
    end

    relation :realized_pnl do
      field(:book, :atom)
      field(:instrument, :atom)
      field(:pnl, :decimal)
    end

    relation :remaining_any do
      field(:book, :atom)
      field(:instrument, :atom)
    end

    relation :position do
      field(:book, :atom)
      field(:instrument, :atom)
      field(:quantity, :decimal)
    end

    relation :lot_cost do
      field(:buy_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:cost, :decimal)
    end

    relation :remaining_cost do
      field(:book, :atom)
      field(:instrument, :atom)
      field(:cost, :decimal)
    end

    relation :unpriced do
      field(:book, :atom)
      field(:instrument, :atom)
    end

    relation :market_value do
      field(:book, :atom)
      field(:instrument, :atom)
      field(:value, :decimal)
    end

    relation :unrealized_contrib do
      field(:buy_id, :atom)
      field(:book, :atom)
      field(:instrument, :atom)
      field(:pnl, :decimal)
    end

    relation :unrealized_pnl do
      field(:book, :atom)
      field(:instrument, :atom)
      field(:pnl, :decimal)
    end

    relation :instrument_pnl do
      field(:book, :atom)
      field(:instrument, :atom)
      field(:position, :decimal)
      field(:remaining_cost, :decimal)
      field(:market_value, :decimal)
      field(:realized, :decimal)
      field(:unrealized, :decimal)
      field(:total, :decimal)
    end

    relation :book_complete do
      field(:book, :atom)
    end

    relation :book_pnl do
      field(:book, :atom)
      field(:total, :decimal)
    end

    rule buy(Id, Book, Inst, Qty, Price) do
      trade(Id, Book, Inst, :buy, Qty, Price, _)
    end

    rule sell(Id, Book, Inst, Qty, Price) do
      trade(Id, Book, Inst, :sell, Qty, Price, _)
    end

    rule instrument_key(Book, Inst) do
      trade(_, Book, Inst, _, _, _, _)
    end

    rule allocated_buy(BuyId) do
      lot_allocation(_, BuyId, _)
    end

    rule allocated_qty(BuyId, Total) do
      lot_allocation(_, BuyId, Qty)
      sum(Qty, Total)
    end

    rule remaining_lot(BuyId, Book, Inst, Qty, Price) do
      buy(BuyId, Book, Inst, Qty, Price)
      not_(allocated_buy(BuyId))
    end

    rule remaining_lot(BuyId, Book, Inst, Rem, Price) do
      buy(BuyId, Book, Inst, Qty, Price)
      allocated_qty(BuyId, Alloc)
      sub(Qty, Alloc, Rem)
      gt(Rem, decimal("0"))
    end

    rule remaining_any(Book, Inst) do
      remaining_lot(_, Book, Inst, _, _)
    end

    rule position(Book, Inst, Qty) do
      remaining_lot(_, Book, Inst, Rem, _)
      sum(Rem, Qty)
    end

    rule position(Book, Inst, decimal("0")) do
      instrument_key(Book, Inst)
      not_(remaining_any(Book, Inst))
    end

    rule lot_cost(BuyId, Book, Inst, Cost) do
      remaining_lot(BuyId, Book, Inst, Qty, Price)
      mul(Qty, Price, Cost)
    end

    rule remaining_cost(Book, Inst, Cost) do
      lot_cost(_, Book, Inst, LotCost)
      sum(LotCost, Cost)
    end

    rule remaining_cost(Book, Inst, decimal("0")) do
      instrument_key(Book, Inst)
      not_(remaining_any(Book, Inst))
    end

    rule realized_contrib(SellId, BuyId, Book, Inst, Pnl) do
      lot_allocation(SellId, BuyId, Qty)
      sell(SellId, Book, Inst, _, SellPrice)
      buy(BuyId, Book, Inst, _, BuyPrice)
      sub(SellPrice, BuyPrice, Diff)
      mul(Qty, Diff, Pnl)
    end

    rule realized_any(Book, Inst) do
      realized_contrib(_, _, Book, Inst, _)
    end

    rule realized_pnl(Book, Inst, Pnl) do
      realized_contrib(_, _, Book, Inst, Contrib)
      sum(Contrib, Pnl)
    end

    rule realized_pnl(Book, Inst, decimal("0")) do
      instrument_key(Book, Inst)
      not_(realized_any(Book, Inst))
    end

    rule unpriced(Book, Inst) do
      remaining_any(Book, Inst)
      not_(mark(Inst, _))
    end

    rule market_value(Book, Inst, Value) do
      position(Book, Inst, Qty)
      mark(Inst, Price)
      mul(Qty, Price, Value)
    end

    rule market_value(Book, Inst, decimal("0")) do
      instrument_key(Book, Inst)
      not_(remaining_any(Book, Inst))
    end

    rule unrealized_contrib(BuyId, Book, Inst, Pnl) do
      remaining_lot(BuyId, Book, Inst, Qty, CostPrice)
      mark(Inst, Mark)
      sub(Mark, CostPrice, Diff)
      mul(Qty, Diff, Pnl)
    end

    rule unrealized_pnl(Book, Inst, Pnl) do
      unrealized_contrib(_, Book, Inst, Contrib)
      sum(Contrib, Pnl)
    end

    rule unrealized_pnl(Book, Inst, decimal("0")) do
      instrument_key(Book, Inst)
      not_(remaining_any(Book, Inst))
    end

    rule instrument_pnl(Book, Inst, Pos, Cost, Mkt, Realized, Unrealized, Total) do
      position(Book, Inst, Pos)
      remaining_cost(Book, Inst, Cost)
      market_value(Book, Inst, Mkt)
      realized_pnl(Book, Inst, Realized)
      unrealized_pnl(Book, Inst, Unrealized)
      add(Realized, Unrealized, Total)
    end

    rule book_complete(Book) do
      instrument_key(Book, _)
      not_(unpriced(Book, _))
    end

    rule book_pnl(Book, Total) do
      book_complete(Book)
      instrument_pnl(Book, _, _, _, _, _, _, InstTotal)
      sum(InstTotal, Total)
    end

    query :positions_above, book: :atom, threshold: :decimal do
      find(Inst, Qty, Total)

      where do
        instrument_pnl(Book, Inst, Qty, _, _, _, _, Total)
        eq(Book, param(:book))
        gt(Total, param(:threshold))
      end
    end
  end

  @golden_trades [
    {:t1, :alpha, :xyz, :buy, "100", "10.00", 1},
    {:t2, :alpha, :xyz, :buy, "50", "12.00", 2},
    {:t3, :alpha, :xyz, :sell, "120", "15.00", 3},
    {:t4, :alpha, :abc, :buy, "10", "20.00", 4},
    {:t5, :beta, :xyz, :buy, "5", "11.00", 5}
  ]

  @golden_marks [{:xyz, "14.00"}, {:abc, "18.00"}]
  @golden_allocations [{:t3, :t1, "100"}, {:t3, :t2, "20"}]

  @doc "Golden trade facts for the Livebook snapshot."
  def golden_trades, do: Enum.map(@golden_trades, &trade_tuple/1)

  @doc "Golden mark facts for the Livebook snapshot."
  def golden_marks, do: Enum.map(@golden_marks, fn {i, p} -> {i, Decimal.new(p)} end)

  @doc "Golden FIFO allocations: T3 takes 100 from T1 and 20 from T2."
  def golden_allocations do
    Enum.map(@golden_allocations, fn {s, b, q} -> {s, b, Decimal.new(q)} end)
  end

  @doc "Converts a trade tuple with string quantities into Decimal values."
  def trade_tuple({id, book, inst, side, qty, price, seq}) do
    {id, book, inst, side, Decimal.new(qty), Decimal.new(price), seq}
  end

  @doc "Canonical Decimal used in explanation lookups."
  def d(value), do: ExDatalog.Value.canonical(Decimal.new(value))

  @doc """
  Validates trades, marks, and allocations.

  Returns `{:ok, trades}` or `{:error, reason}`. Never raises.
  """
  def validate(trades, marks, allocations) do
    try do
      with {:ok, trades} <- unique_trades(trades),
           :ok <- unique_marks(marks),
           :ok <- valid_sides(trades),
           :ok <- positive_quantities(trades),
           :ok <- allocation_keys(trades, allocations),
           :ok <- allocation_order(trades, allocations),
           :ok <- allocation_quantities(trades, allocations),
           :ok <- unique_allocations(allocations),
           :ok <- fifo_match(trades, allocations) do
        {:ok, trades}
      end
    rescue
      _ -> {:error, :invalid_input}
    end
  end

  @doc "Builds the P&L program from validated inputs."
  def program(trades, marks, allocations) do
    {:ok, trades} = validate(trades, marks, allocations)

    Rules.new()
    |> add_all("trade", trades)
    |> add_all("mark", marks)
    |> add_all("lot_allocation", allocations)
  end

  @doc "Materializes the P&L program. `opts` are passed to `ExDatalog.materialize/2`."
  def materialize(trades, marks, allocations, opts \\ []) do
    trades
    |> program(marks, allocations)
    |> ExDatalog.materialize(opts)
  end

  @doc "Returns the `instrument_pnl` relation as a MapSet."
  def instrument_table(knowledge) do
    knowledge
    |> Knowledge.get("instrument_pnl")
    |> MapSet.new()
  end

  @doc "Returns book totals. An unpriced book is omitted from `book_pnl`."
  def book_totals(knowledge) do
    knowledge
    |> Knowledge.get("book_pnl")
    |> Map.new(fn {book, total} -> {book, total} end)
  end

  @doc "Independent reducer used to check the Datalog result."
  def reference(trades, marks, allocations) do
    {:ok, trades} = validate(trades, marks, allocations)

    buys =
      for {id, book, inst, :buy, qty, price, seq} <- trades, do: {id, book, inst, qty, price, seq}

    sells =
      Map.new(
        for {id, book, inst, :sell, qty, price, _seq} <- trades,
            do: {id, {book, inst, qty, price}}
      )

    marks_map = Map.new(marks)
    allocated_by_buy = sum_alloc_by_buy(allocations)

    remaining =
      Enum.flat_map(buys, fn {id, book, inst, qty, price, _seq} ->
        rem = Decimal.sub(qty, Map.get(allocated_by_buy, id, Decimal.new(0)))

        if Decimal.compare(rem, 0) == :gt do
          [{id, book, inst, rem, price}]
        else
          []
        end
      end)

    keys =
      trades
      |> Enum.map(fn {_id, book, inst, _side, _qty, _price, _seq} -> {book, inst} end)
      |> Enum.uniq()

    realized =
      Enum.reduce(allocations, %{}, fn {sell_id, buy_id, qty}, acc ->
        {book, inst, _sell_qty, sell_price} = Map.fetch!(sells, sell_id)

        {_id, ^book, ^inst, _buy_qty, buy_price, _seq} =
          Enum.find(buys, fn {id, _, _, _, _, _} -> id == buy_id end)

        pnl = Decimal.mult(qty, Decimal.sub(sell_price, buy_price))
        Map.update(acc, {book, inst}, pnl, &Decimal.add(&1, pnl))
      end)

    instruments =
      Enum.map(keys, fn {book, inst} ->
        lots = Enum.filter(remaining, fn {_id, b, i, _q, _p} -> {b, i} == {book, inst} end)
        pos = sum_decimal(Enum.map(lots, fn {_id, _b, _i, q, _p} -> q end))
        cost = sum_decimal(Enum.map(lots, fn {_id, _b, _i, q, p} -> Decimal.mult(q, p) end))
        realized_pnl = Map.get(realized, {book, inst}, Decimal.new(0))

        {market, unrealized, status} =
          cond do
            Decimal.compare(pos, 0) != :gt ->
              {Decimal.new(0), Decimal.new(0), :priced}

            Map.has_key?(marks_map, inst) ->
              mark = Map.fetch!(marks_map, inst)
              market = Decimal.mult(pos, mark)

              unrealized =
                sum_decimal(
                  Enum.map(lots, fn {_id, _b, _i, q, p} ->
                    Decimal.mult(q, Decimal.sub(mark, p))
                  end)
                )

              {market, unrealized, :priced}

            true ->
              {nil, nil, :unpriced}
          end

        total =
          if status == :priced do
            Decimal.add(realized_pnl, unrealized)
          else
            nil
          end

        %{
          book: book,
          instrument: inst,
          position: canon(pos),
          remaining_cost: canon(cost),
          market_value: canon_or_nil(market),
          realized: canon(realized_pnl),
          unrealized: canon_or_nil(unrealized),
          total: canon_or_nil(total),
          status: status
        }
      end)

    books =
      instruments
      |> Enum.group_by(& &1.book)
      |> Map.new(fn {book, rows} ->
        if Enum.any?(rows, &(&1.status == :unpriced)) do
          {book, :incomplete}
        else
          {book, canon(sum_decimal(Enum.map(rows, & &1.total)))}
        end
      end)

    %{instruments: instruments, books: books}
  end

  @doc "Builds FIFO allocations from trades. Exact duplicate trades are removed first."
  def allocate_fifo(trades) do
    trades = Enum.uniq(trades)

    buys =
      trades
      |> Enum.filter(fn {_id, _b, _i, side, _q, _p, _s} -> side == :buy end)
      |> Enum.sort_by(fn {id, _b, _i, _side, _q, _p, seq} -> {seq, id} end)

    sells =
      trades
      |> Enum.filter(fn {_id, _b, _i, side, _q, _p, _s} -> side == :sell end)
      |> Enum.sort_by(fn {id, _b, _i, _side, _q, _p, seq} -> {seq, id} end)

    {allocations, _lots} =
      Enum.reduce(sells, {[], remaining_buys(buys)}, fn {sell_id, book, inst, _side, qty, _price,
                                                         seq},
                                                        {acc, lots} ->
        {taken, lots} = take_fifo(lots, book, inst, qty, sell_id, seq, [])
        {acc ++ taken, lots}
      end)

    allocations
  end

  defp remaining_buys(buys) do
    Enum.map(buys, fn {id, book, inst, _side, qty, _price, seq} -> {id, book, inst, qty, seq} end)
  end

  defp take_fifo(lots, book, inst, qty, sell_id, sell_seq, taken) do
    if Decimal.compare(qty, 0) != :gt do
      {Enum.reverse(taken), lots}
    else
      case Enum.split_while(lots, fn {_id, b, i, rem, buy_seq} ->
             {b, i} != {book, inst} or Decimal.compare(rem, 0) != :gt or buy_seq >= sell_seq
           end) do
        {_skip, []} ->
          raise ArgumentError, "oversell"

        {skip, [{buy_id, ^book, ^inst, rem, buy_seq} | rest]} ->
          use_qty = if Decimal.compare(rem, qty) == :lt, do: rem, else: qty
          lots = skip ++ [{buy_id, book, inst, Decimal.sub(rem, use_qty), buy_seq} | rest]

          take_fifo(lots, book, inst, Decimal.sub(qty, use_qty), sell_id, sell_seq, [
            {sell_id, buy_id, use_qty} | taken
          ])
      end
    end
  end

  defp add_all(program, relation, rows) do
    Enum.reduce(rows, program, fn row, acc ->
      Program.add_fact(acc, relation, Tuple.to_list(row))
    end)
  end

  defp unique_trades(trades) do
    grouped = Enum.group_by(trades, &elem(&1, 0))

    if Enum.any?(grouped, fn {_id, rows} -> length(Enum.uniq(rows)) > 1 end) do
      {:error, :duplicate_trade_id}
    else
      {:ok, Enum.uniq(trades)}
    end
  end

  defp valid_sides(trades) do
    if Enum.all?(trades, fn {_id, _b, _i, side, _q, _p, _s} -> side in [:buy, :sell] end) do
      :ok
    else
      {:error, :invalid_side}
    end
  end

  defp unique_allocations(allocations) do
    keys = Enum.map(allocations, fn {sell_id, buy_id, _qty} -> {sell_id, buy_id} end)

    if keys == Enum.uniq(keys) do
      :ok
    else
      {:error, :duplicate_allocation}
    end
  end

  defp allocation_order(trades, allocations) do
    trade_map = Map.new(trades, fn trade -> {elem(trade, 0), trade} end)

    Enum.reduce_while(allocations, :ok, fn {sell_id, buy_id, _qty}, :ok ->
      {_sid, _sb, _si, :sell, _sq, _sp, sell_seq} = Map.fetch!(trade_map, sell_id)
      {_bid, _bb, _bi, :buy, _bq, _bp, buy_seq} = Map.fetch!(trade_map, buy_id)

      if buy_seq < sell_seq do
        {:cont, :ok}
      else
        {:halt, {:error, :allocation_order}}
      end
    end)
  end

  defp fifo_match(trades, allocations) do
    expected = allocate_fifo(trades)

    if canonical_allocations(allocations) == canonical_allocations(expected) do
      :ok
    else
      {:error, :allocation_mismatch}
    end
  end

  defp canonical_allocations(allocations) do
    allocations
    |> Enum.map(fn {sell_id, buy_id, qty} ->
      {sell_id, buy_id, ExDatalog.Value.canonical(qty)}
    end)
    |> Enum.sort()
  end

  defp unique_marks(marks) do
    instruments = Enum.map(marks, &elem(&1, 0))

    if instruments == Enum.uniq(instruments) do
      :ok
    else
      {:error, :duplicate_mark}
    end
  end

  defp positive_quantities(trades) do
    if Enum.all?(trades, fn {_id, _b, _i, _s, qty, price, _seq} ->
         Decimal.compare(qty, 0) == :gt and Decimal.compare(price, 0) == :gt
       end) do
      :ok
    else
      {:error, :non_positive_quantity_or_price}
    end
  end

  defp allocation_keys(trades, allocations) do
    buys = MapSet.new(for {id, _b, _i, :buy, _q, _p, _s} <- trades, do: id)
    sells = MapSet.new(for {id, _b, _i, :sell, _q, _p, _s} <- trades, do: id)
    trade_map = Map.new(trades, fn trade -> {elem(trade, 0), trade} end)

    Enum.reduce_while(allocations, :ok, fn {sell_id, buy_id, _qty}, :ok ->
      cond do
        sell_id not in sells or buy_id not in buys ->
          {:halt, {:error, :unknown_allocation_id}}

        true ->
          {_sid, sbook, sinst, :sell, _sq, _sp, _ss} = Map.fetch!(trade_map, sell_id)
          {_bid, bbook, binst, :buy, _bq, _bp, _bs} = Map.fetch!(trade_map, buy_id)

          if {sbook, sinst} == {bbook, binst} do
            {:cont, :ok}
          else
            {:halt, {:error, :allocation_mismatch}}
          end
      end
    end)
  end

  defp allocation_quantities(trades, allocations) do
    buy_qty = Map.new(for {id, _b, _i, :buy, qty, _p, _s} <- trades, do: {id, qty})
    sell_qty = Map.new(for {id, _b, _i, :sell, qty, _p, _s} <- trades, do: {id, qty})
    by_buy = sum_alloc_by_buy(allocations)
    by_sell = sum_alloc_by_sell(allocations)

    oversold_buy =
      Enum.any?(by_buy, fn {id, qty} ->
        Decimal.compare(qty, Map.fetch!(buy_qty, id)) == :gt
      end)

    unmatched_sell =
      Enum.any?(sell_qty, fn {id, qty} ->
        Decimal.compare(Map.get(by_sell, id, Decimal.new(0)), qty) != :eq
      end)

    oversold_sell =
      Enum.any?(by_sell, fn {id, qty} ->
        Decimal.compare(qty, Map.fetch!(sell_qty, id)) == :gt
      end)

    cond do
      oversold_buy or oversold_sell -> {:error, :oversell}
      unmatched_sell -> {:error, :incomplete_allocation}
      true -> :ok
    end
  end

  defp sum_alloc_by_buy(allocations) do
    Enum.reduce(allocations, %{}, fn {_sell, buy, qty}, acc ->
      Map.update(acc, buy, qty, &Decimal.add(&1, qty))
    end)
  end

  defp sum_alloc_by_sell(allocations) do
    Enum.reduce(allocations, %{}, fn {sell, _buy, qty}, acc ->
      Map.update(acc, sell, qty, &Decimal.add(&1, qty))
    end)
  end

  defp sum_decimal(values) do
    Enum.reduce(values, Decimal.new(0), &Decimal.add(&2, &1))
  end

  defp canon(value), do: ExDatalog.Value.canonical(value)
  defp canon_or_nil(nil), do: nil
  defp canon_or_nil(value), do: canon(value)
end
