defmodule Lux.LLM.Cache do
  @moduledoc """
  High-performance, in-memory ETS response caching indexed by SHA-256 digests
  computed across prompt, tools, model, and operational options.
  """
  use GenServer

  @table_name :lux_llm_cache

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def compute_key(prompt, tools, options) do
    prompt_str = to_string(prompt)
    tools_str = inspect(tools)
    model_str = to_string(Map.get(options, :model, ""))
    temp_str = to_string(Map.get(options, :temperature, "default"))

    data = "#{prompt_str}|#{tools_str}|#{model_str}|#{temp_str}"
    :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)
  end

  def get(cache_key) do
    now = System.system_time(:second)

    case :ets.lookup(@table_name, cache_key) do
      [{^cache_key, response, expires_at}] when expires_at > now ->
        {:ok, response}

      [{^cache_key, _response, _expired}] ->
        :ets.delete(@table_name, cache_key)
        :miss

      [] ->
        :miss
    end
  catch
    :error, :badarg -> :miss
  end

  def put(cache_key, response, ttl_seconds \\ 3600) do
    expires_at = System.system_time(:second) + ttl_seconds
    :ets.insert(@table_name, {cache_key, response, expires_at})
    :ok
  catch
    :error, :badarg -> :ok
  end

  def clear do
    :ets.delete_all_objects(@table_name)
    :ok
  catch
    :error, :badarg -> :ok
  end

  @impl true
  def init(_opts) do
    table =
      case :ets.info(@table_name) do
        :undefined -> :ets.new(@table_name, [:set, :public, :named_table, read_concurrency: true])
        _ -> @table_name
      end

    {:ok, %{table: table}}
  end
end
