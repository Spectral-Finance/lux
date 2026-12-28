defmodule Lux.LLM.Registry do
  @moduledoc """
  Dynamic registry and health monitor for LLM providers in Lux.
  Supports discovery by capabilities, status queries, and circuit-breaker states.
  """
  use GenServer

  @default_providers [
    %{
      name: :anthropic,
      module: Lux.LLM.Anthropic,
      capabilities: [:tool_calling, :structured_output, :streaming],
      default_model: "claude-3-opus-20240229",
      cost_input_1m: 15.00,
      cost_output_1m: 75.00,
      healthy: true,
      consecutive_failures: 0
    },
    %{
      name: :openai,
      module: Lux.LLM.OpenAI,
      capabilities: [:tool_calling, :structured_output, :json_mode, :streaming],
      default_model: "gpt-4o",
      cost_input_1m: 5.00,
      cost_output_1m: 15.00,
      healthy: true,
      consecutive_failures: 0
    },
    %{
      name: :together_ai,
      module: Lux.LLM.TogetherAI,
      capabilities: [:tool_calling, :streaming],
      default_model: "mistralai/Mistral-7B-Instruct-v0.2",
      cost_input_1m: 0.20,
      cost_output_1m: 0.20,
      healthy: true,
      consecutive_failures: 0
    },
    %{
      name: :mira,
      module: Lux.LLM.Mira,
      capabilities: [:tool_calling, :streaming],
      default_model: "llama-3.1-8b-instruct",
      cost_input_1m: 0.15,
      cost_output_1m: 0.15,
      healthy: true,
      consecutive_failures: 0
    }
  ]

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def register(registry \\ __MODULE__, provider_attrs) when is_map(provider_attrs) do
    GenServer.call(registry, {:register, provider_attrs})
  end

  def lookup(registry \\ __MODULE__, provider_name) when is_atom(provider_name) do
    GenServer.call(registry, {:lookup, provider_name})
  end

  def list_all(registry \\ __MODULE__) do
    GenServer.call(registry, :list_all)
  end

  def find_by_capability(registry \\ __MODULE__, capability) when is_atom(capability) do
    GenServer.call(registry, {:find_by_capability, capability})
  end

  def mark_healthy(registry \\ __MODULE__, provider_name) do
    GenServer.call(registry, {:mark_healthy, provider_name})
  end

  def mark_failure(registry \\ __MODULE__, provider_name, reason) do
    GenServer.call(registry, {:mark_failure, provider_name, reason})
  end

  @impl true
  def init(_opts) do
    providers_map =
      Enum.reduce(@default_providers, %{}, fn p, acc ->
        Map.put(acc, p.name, p)
      end)

    {:ok, %{providers: providers_map}}
  end

  @impl true
  def handle_call({:register, attrs}, _from, state) do
    name = attrs.name
    provider = Map.merge(%{healthy: true, consecutive_failures: 0}, attrs)
    new_providers = Map.put(state.providers, name, provider)
    {:reply, {:ok, provider}, %{state | providers: new_providers}}
  end

  @impl true
  def handle_call({:lookup, name}, _from, state) do
    {:reply, Map.get(state.providers, name), state}
  end

  @impl true
  def handle_call(:list_all, _from, state) do
    {:reply, Map.values(state.providers), state}
  end

  @impl true
  def handle_call({:find_by_capability, cap}, _from, state) do
    matches =
      state.providers
      |> Map.values()
      |> Enum.filter(fn p -> p.healthy and cap in (p[:capabilities] || []) end)

    {:reply, matches, state}
  end

  @impl true
  def handle_call({:mark_healthy, name}, _from, state) do
    case Map.get(state.providers, name) do
      nil ->
        {:reply, {:error, :not_found}, state}

      provider ->
        updated = %{provider | healthy: true, consecutive_failures: 0}
        {:reply, :ok, %{state | providers: Map.put(state.providers, name, updated)}}
    end
  end

  @impl true
  def handle_call({:mark_failure, name, _reason}, _from, state) do
    case Map.get(state.providers, name) do
      nil ->
        {:reply, {:error, :not_found}, state}

      provider ->
        failures = (provider[:consecutive_failures] || 0) + 1
        healthy = failures < 3
        updated = %{provider | consecutive_failures: failures, healthy: healthy}
        {:reply, :ok, %{state | providers: Map.put(state.providers, name, updated)}}
    end
  end
end
