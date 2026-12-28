defmodule SchemaDocs.MixProject do
  use Mix.Project

  def project do
    [
      app: :schema_docs,
      version: "0.0.0",
      elixir: "~> 1.17",
      deps: deps(),
      docs: [main: "DownstreamSchema"]
    ]
  end

  def application, do: [extra_applications: []]

  defp deps do
    [
      {:ex_datalog, path: "../.."},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end
end
