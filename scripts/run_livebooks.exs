# Executes Elixir cells from packaged Livebooks against the local checkout.
# Mix.install cells are skipped. Remaining cells in a notebook share one binding.

livebooks = [
  "livebooks/quickstart.livemd",
  "livebooks/examples.livemd",
  "livebooks/ex_datalog_dsl.livemd",
  "livebooks/ex_datalog_v050.livemd",
  "livebooks/positions_pnl.livemd"
]

defmodule LivebookRunner do
  def cells(path) do
    path
    |> File.read!()
    |> String.split("\n")
    |> extract(nil, [])
    |> Enum.reverse()
  end

  defp extract([], nil, cells), do: cells

  defp extract([], buf, cells) when is_list(buf) do
    [Enum.join(Enum.reverse(buf), "\n") | cells]
  end

  defp extract([line | rest], nil, cells) do
    if String.starts_with?(line, "```elixir") do
      extract(rest, [], cells)
    else
      extract(rest, nil, cells)
    end
  end

  defp extract([line | rest], buf, cells) do
    if line == "```" do
      extract(rest, nil, [Enum.join(Enum.reverse(buf), "\n") | cells])
    else
      extract(rest, [line | buf], cells)
    end
  end
end

Mix.Task.run("compile")

Enum.each(livebooks, fn path ->
  IO.puts("==> #{path}")

  script =
    path
    |> LivebookRunner.cells()
    |> Enum.reject(fn code ->
      trimmed = String.trim(code)
      trimmed == "" or String.contains?(trimmed, "Mix.install")
    end)
    |> Enum.join("\n")

  try do
    Code.eval_string(script, [], file: path)
  rescue
    e ->
      IO.puts("#{path} raised #{inspect(e.__struct__)}: #{Exception.message(e)}")
      reraise e, __STACKTRACE__
  end
end)

IO.puts("livebooks ok")
