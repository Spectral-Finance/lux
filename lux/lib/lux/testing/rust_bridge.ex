defmodule Lux.Testing.RustBridge do
  @moduledoc """
  Utilities for bridging Elixir tests with Rust components.
  Provides mechanisms to export Elixir fixtures to JSON for Rust consumption.
  """

  @doc """
  Exports a map or struct as a JSON fixture for Rust tests.
  """
  def export_fixture(name, data) do
    path = Path.join(["priv", "test_fixtures", "#{name}.json"])
    File.mkdir_p!(Path.dirname(path))
    
    encoded = Jason.encode!(data, pretty: true)
    File.write!(path, encoded)
    path
  end

  @doc """
  Helper to clean up exported fixtures.
  """
  def clean_fixtures do
    File.rm_rf!("priv/test_fixtures")
  end
end
