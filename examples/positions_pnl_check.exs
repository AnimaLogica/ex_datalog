Code.require_file("positions_pnl.ex", __DIR__)

trades = PositionsPnL.golden_trades()
marks = PositionsPnL.golden_marks()
allocations = PositionsPnL.golden_allocations()
{:ok, knowledge} = PositionsPnL.materialize(trades, marks, allocations)
reference = PositionsPnL.reference(trades, marks, allocations)

unless PositionsPnL.book_totals(knowledge)[:alpha] == PositionsPnL.d("600") do
  raise "alpha book total mismatch"
end

unless reference.books[:alpha] == PositionsPnL.d("600") do
  raise "reference alpha book total mismatch"
end

IO.puts("golden ok")
