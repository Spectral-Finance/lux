defmodule Mix.Tasks.Lux.Test.Rust do
  use Mix.Task

  @shortdoc "Runs Rust tests for Lux agents and components"

  @moduledoc """
  This task searches for Rust projects within the Lux ecosystem and executes `cargo test`.
  It also supports coverage reporting if `cargo-tarpaulin` is installed.

  ## Options
    * `--coverage` - Runs tests with tarpaulin to generate coverage reports.
    * `--project <path>` - Runs tests for a specific Rust project.
  """

  def run(args) do
    {opts, _} = OptionParser.parse(args, switches: [coverage: :boolean, project: :string])

    rust_projects = find_rust_projects(opts[:project])

    if Enum.empty?(rust_projects) do
      Mix.shell().info("No Rust projects found to test.")
    else
      Enum.each(rust_projects, &run_tests(&1, opts))
    end
  end

  defp find_rust_projects(nil) do
    # Default search in common locations
    ["rust", "native", "lux_rust"]
    |> Enum.filter(&File.dir?/1)
  end

  defp find_rust_projects(path), do: [path]

  defp run_tests(path, opts) do
    Mix.shell().info("==> Running Rust tests in #{path}...")

    command = if opts[:coverage], do: "tarpaulin", else: "test"
    args = if opts[:coverage], do: ["--out", "Xml"], else: []

    case System.cmd("cargo", [command | args], cd: path, into: IO.stream(:stdio, :line)) do
      {_, 0} ->
        Mix.shell().info([:green, "Rust tests passed in #{path}"])

      {_, exit_code} ->
        Mix.shell().error("Rust tests failed in #{path} with exit code #{exit_code}")
        exit({:shutdown, exit_code})
    end
  end
end
