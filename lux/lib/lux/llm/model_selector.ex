defmodule Lux.LLM.ModelSelector do
  @moduledoc """
  Intelligent model selection engine that determines the optimal provider chain
  based on capability requirements and optimization strategies.
  """

  @type strategy :: :cost_optimized | :latency_optimized | :reasoning_optimized | :balanced

  @doc """
  Selects an ordered list of providers based on strategy and required capabilities.
  """
  def select_chain(available_providers, opts \\ []) do
    strategy = Keyword.get(opts, :strategy, :balanced)
    required_caps = Keyword.get(opts, :required_capabilities, [])

    available_providers
    |> Enum.filter(&provider_eligible?(&1, required_caps))
    |> sort_by_strategy(strategy)
  end

  defp provider_eligible?(provider, required_caps) do
    provider.healthy and Enum.all?(required_caps, fn cap -> cap in (provider[:capabilities] || []) end)
  end

  defp sort_by_strategy(providers, :cost_optimized) do
    Enum.sort_by(providers, fn p -> (p[:cost_input_1m] || 1.0) + (p[:cost_output_1m] || 1.0) end, :asc)
  end

  defp sort_by_strategy(providers, :reasoning_optimized) do
    priority_order = [:anthropic, :openai, :together_ai, :mira]
    sort_by_priority(providers, priority_order)
  end

  defp sort_by_strategy(providers, :latency_optimized) do
    priority_order = [:together_ai, :mira, :openai, :anthropic]
    sort_by_priority(providers, priority_order)
  end

  defp sort_by_strategy(providers, :balanced) do
    priority_order = [:openai, :anthropic, :together_ai, :mira]
    sort_by_priority(providers, priority_order)
  end

  defp sort_by_priority(providers, priority_order) do
    Enum.sort_by(providers, fn p ->
      case Enum.find_index(priority_order, &(&1 == p.name)) do
        nil -> 99
        idx -> idx
      end
    end)
  end
end
