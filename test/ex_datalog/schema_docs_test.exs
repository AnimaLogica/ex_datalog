defmodule ExDatalog.SchemaDocsTest do
  use ExUnit.Case, async: false

  test "QueryMeta, Field, and RelationMeta have public documentation" do
    for module <- [
          ExDatalog.Schema.QueryMeta,
          ExDatalog.Schema.Field,
          ExDatalog.Schema.RelationMeta
        ] do
      {:docs_v1, _, _, _, module_doc, _, _} = Code.fetch_docs(module)
      refute module_doc in [:hidden, :none]
    end
  end

  @tag timeout: 180_000
  test "a downstream schema builds ExDoc without hidden query metadata" do
    fixture = Path.expand("../../fixtures/schema_docs", __DIR__)

    {deps_out, deps_status} =
      System.cmd("mix", ["deps.get"],
        cd: fixture,
        stderr_to_stdout: true,
        env: [{"MIX_ENV", "dev"}]
      )

    assert deps_status == 0, deps_out

    {output, status} =
      System.cmd("mix", ["docs", "--warnings-as-errors"],
        cd: fixture,
        stderr_to_stdout: true,
        env: [{"MIX_ENV", "dev"}]
      )

    assert status == 0, output
    refute output =~ "ExDatalog.Schema.QueryMeta.t()"
  end
end
