defmodule Lux.LLM.CostTracker do
  @moduledoc """
  Precision token accounting, real-time USD cost calculation, and aggregate usage telemetry.
  """
  use GenServer

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def calculate_cost(prompt_tokens, completion_tokens, cost_in_1m, cost_out_1m) do
    p = (prompt_tokens || 0) / 1_000_000.0 * (cost_in_1m || 0.0)
    c = (completion_tokens || 0) / 1_000_000.0 * (cost_out_1m || 0.0)
    Float.round(p + c, 6)
  end

  def record_request(tracker \\ __MODULE__, provider_name, model, prompt_tokens, completion_tokens, cost_usd, latency_ms) do
    GenServer.cast(tracker, {:record, provider_name, model, prompt_tokens, completion_tokens, cost_usd, latency_ms})
  end

  def get_summary(tracker \\ __MODULE__) do
    GenServer.call(tracker, :get_summary)
  end

  def reset(tracker \\ __MODULE__) do
    GenServer.call(tracker, :reset)
  end

  @impl true
  def init(_opts) do
    {:ok, %{total_tokens: 0, total_cost_usd: 0.0, requests: 0, by_provider: %{}}}
  end

  @impl true
  def handle_cast({:record, prov, _model, p_toks, c_toks, cost, latency}, state) do
    p_toks = p_toks || 0
    c_toks = c_toks || 0
    toks = p_toks + c_toks
    cost = cost || 0.0

    prov_stats =
      Map.get(state.by_provider, prov, %{requests: 0, tokens: 0, cost_usd: 0.0, total_latency: 0})

    updated_prov = %{
      requests: prov_stats.requests + 1,
      tokens: prov_stats.tokens + toks,
      cost_usd: Float.round(prov_stats.cost_usd + cost, 6),
      total_latency: prov_stats.total_latency + latency
    }

    new_state = %{
      total_tokens: state.total_tokens + toks,
      total_cost_usd: Float.round(state.total_cost_usd + cost, 6),
      requests: state.requests + 1,
      by_provider: Map.put(state.by_provider, prov, updated_prov)
    }

    {:noreply, new_state}
  end

  @impl true
  def handle_call(:get_summary, _from, state) do
    {:reply, state, state}
  end

  @impl true
  def handle_call(:reset, _from, _state) do
    {:reply, :ok, %{total_tokens: 0, total_cost_usd: 0.0, requests: 0, by_provider: %{}}}
  end
end
