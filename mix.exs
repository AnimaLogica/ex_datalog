defmodule ExDatalog.MixProject do
  use Mix.Project

  @version "0.7.0"
  @source_url "https://github.com/AnimaLogica/ex_datalog"

  def project do
    [
      app: :ex_datalog,
      version: @version,
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: aliases(),
      dialyzer: dialyzer(),

      # Hex metadata
      description:
        "A production-grade pure Elixir Datalog engine with semi-naive fixpoint evaluation.",
      package: package(),

      # ExDoc
      name: "ExDatalog",
      source_url: @source_url,
      homepage_url: @source_url,
      docs: docs(),

      # Test coverage
      test_coverage: [tool: ExCoveralls],
      cli: cli()
    ]
  end

  def cli do
    [
      preferred_envs: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test,
        "coveralls.github": :test
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger, :telemetry]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:telemetry, "~> 1.2"},
      {:decimal, "~> 3.2"},
      # Dev + test tooling
      {:ex_doc, "~> 0.34", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:excoveralls, "~> 0.18", only: :test},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.1", only: [:dev, :test]},
      {:benchee, "~> 1.3", only: :dev, runtime: false},
      {:ex_slop, "~> 0.1", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get"],
      lint: [
        "format --check-formatted",
        "credo --strict",
        "dialyzer --format github"
      ],
      "lint.fix": ["format", "credo --strict"],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --check-unused",
        "format"
      ],
      "test.ci": &verify/1
    ]
  end

  defp dialyzer do
    [
      plt_add_apps: [:ex_unit],
      plt_file: {:no_warn, "priv/plts/dialyzer.plt"},
      flags: [:error_handling, :underspecs]
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      maintainers: ["Thanos Vassilakis"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib .formatter.exs mix.exs README.md LICENSE CHANGELOG.md docs examples
           livebooks/quickstart.livemd livebooks/examples.livemd
           livebooks/ex_datalog_dsl.livemd livebooks/ex_datalog_v050.livemd
           livebooks/positions_pnl.livemd)
    ]
  end

  defp docs do
    [
      main: "ExDatalog",
      source_ref: "v#{@version}",
      source_url: @source_url,
      extras: [
        "README.md",
        "CHANGELOG.md",
        {"docs/what-is-datalog.md", filename: "what-is-datalog", title: "What is Datalog?"},
        {"docs/constraints.md", filename: "constraints", title: "Constraints"},
        {"docs/storage_backends.md", filename: "storage-backends", title: "Storage Backends"},
        {"livebooks/quickstart.livemd", filename: "quickstart", title: "Quickstart Tutorial"},
        {"livebooks/examples.livemd", filename: "examples", title: "Examples"},
        {"livebooks/ex_datalog_dsl.livemd", filename: "dsl-tutorial", title: "DSL Tutorial"},
        {"docs/migration_dsl.md",
         filename: "migration-dsl", title: "Migration: Builder API → DSL"},
        {"docs/articles/01_why_datalog_on_the_beam.md",
         filename: "why-datalog-on-the-beam", title: "Why Datalog on the BEAM"},
        {"docs/articles/02_building_an_elixir_datalog_dsl.md",
         filename: "building-an-elixir-datalog-dsl", title: "Building an Elixir Datalog DSL"},
        {"docs/articles/03_datalog_rules_as_elixir_macros.md",
         filename: "datalog-rules-as-elixir-macros", title: "Datalog Rules as Elixir Macros"},
        {"docs/articles/04_querying_materialized_knowledge.md",
         filename: "querying-materialized-knowledge", title: "Querying Materialized Knowledge"},
        {"docs/articles/05_negation_constraints_and_safety.md",
         filename: "negation-constraints-and-safety", title: "Negation, Constraints, and Safety"},
        {"docs/articles/06_query_planning_in_datalog.md",
         filename: "query-planning-in-datalog", title: "Query Planning in Datalog"},
        {"docs/articles/07_aggregates_in_datalog.md",
         filename: "aggregates-in-datalog", title: "Aggregates in Datalog"},
        {"docs/articles/08_extending_datalog_with_beam_callbacks.md",
         filename: "extending-datalog-with-beam-callbacks",
         title: "Extending Datalog with BEAM Callbacks"},
        {"docs/articles/09_magic_sets_and_demand_driven_evaluation.md",
         filename: "magic-sets-and-demand-driven-evaluation",
         title: "Magic Sets and Demand-Driven Evaluation"},
        {"docs/migration_v0.5.md", filename: "migration-v0-5", title: "Migration: v0.4 → v0.5"},
        {"docs/migration_v0.6.md", filename: "migration-v0-6", title: "Migration: v0.5 → v0.6"},
        {"docs/migration_v0.7.md", filename: "migration-v0-7", title: "Migration: v0.6 → v0.7"},
        {"livebooks/positions_pnl.livemd", filename: "positions-pnl", title: "Positions and P&L"},
        {"docs/design/v0.7.0_decisions.md",
         filename: "v0-7-0-decisions", title: "v0.7.0 decisions"},
        {"docs/design/goal_directed_reasoning.md",
         filename: "goal-directed-reasoning", title: "Goal-directed reasoning"}
      ],
      groups_for_modules: [
        "Program Builder": [
          ExDatalog.Program,
          ExDatalog.Rule,
          ExDatalog.Atom,
          ExDatalog.Term,
          ExDatalog.Constraint,
          ExDatalog.Query,
          ExDatalog.Value,
          ExDatalog.EvaluationError
        ],
        Validation: [
          ExDatalog.Validator,
          ExDatalog.Validator.Error,
          ExDatalog.Validator.Safety,
          ExDatalog.Validator.Stratification
        ],
        "Compiler & IR": ~r/ExDatalog\.(Compiler|IR).*/,
        Planner: ~r/ExDatalog\.Planner.*/,
        Engine: ~r/ExDatalog\.Engine.*/,
        "Magic Sets": [ExDatalog.MagicSets],
        Storage: ~r/ExDatalog\.Storage.*/,
        Knowledge: [
          ExDatalog.Knowledge,
          ExDatalog.Explain,
          ExDatalog.Telemetry
        ],
        DSL: [
          ExDatalog.Schema,
          ExDatalog.Callback,
          ExDatalog.DSL.CompileError,
          ExDatalog.UnsupportedFeature
        ]
      ]
    ]
  end

  defp verify(_) do
    steps = [
      # ["precommit", :dev],
      {"compile --warnings-as-errors", :dev},
      {"format --check-formatted", :dev},
      {"credo --strict", :dev},
      # {"sobelow --config", :dev},
      {"dialyzer", :dev},
      {"test --cover", :test},
      {"docs --warnings-as-errors", :dev}
    ]

    Enum.each(steps, fn {task, env} ->
      Mix.shell().info(IO.ANSI.format([:bright, "==> mix #{task}", :reset]))

      mix_executable =
        System.find_executable("mix") ||
          Mix.raise("Could not find `mix` executable on PATH")

      {_, exit_code} =
        System.cmd(mix_executable, String.split(task),
          env: [{"MIX_ENV", to_string(env)}],
          into: IO.stream(:stdio, :line),
          stderr_to_stdout: true
        )

      if exit_code != 0 do
        Mix.raise("mix #{task} failed (exit code #{exit_code})")
      end
    end)

    Mix.shell().info(
      IO.ANSI.format([:green, :bright, "\nAll verification checks passed!", :reset])
    )
  end
end
