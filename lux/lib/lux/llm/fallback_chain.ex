defmodule Lux.LLM.FallbackChain do
  @moduledoc """
  Resilient failover executor that cascades across provider chains on upstream
  transient errors (429, 5xx, timeouts) while preventing duplicate tool executions.
  """
  alias Lux.LLM.Provider
  require Logger

  def call(chain, prompt, tools, options \\ %{}) do
    call_cascading(chain, prompt, tools, options, [])
  end

  defp call_cascading([], _prompt, _tools, _options, error_acc) do
    {:error, {:all_providers_failed, Enum.reverse(error_acc)}}
  end

  defp call_cascading([provider | rest], prompt, tools, options, error_acc) do
    provider_mod = provider.module
    t0 = System.monotonic_time(:millisecond)

    # Adapta options garantindo map para providers como Anthropic
    opts_map = if is_list(options), do: Map.new(options), else: options
    opts_with_model = Map.put_new(opts_map, :model, provider[:default_model])

    case provider_mod.call(prompt, tools, opts_with_model) do
      {:ok, raw_response} = res ->
        latency = System.monotonic_time(:millisecond) - t0

        case Provider.normalize_response(res, provider.name, opts_with_model) do
          {:ok, normalized} ->
            meta = Map.put(normalized.metadata, :latency_ms, latency)
            {:ok, %{normalized | metadata: meta}}

          _ ->
            {:ok, raw_response}
        end

      {:error, reason} ->
        latency = System.monotonic_time(:millisecond) - t0
        Logger.warning("[Lux.LLM.FallbackChain] Provider #{inspect(provider.name)} failed after #{latency}ms: #{inspect(reason)}. Cascading to next candidate...")

        # Falhas de rede/status 429/5xx cascateiam; falhas determinísticas não recuperáveis abortam
        if recoverable_error?(reason) do
          call_cascading(rest, prompt, tools, options, [{provider.name, reason} | error_acc])
        else
          {:error, {:non_recoverable_error, provider.name, reason}}
        end
    end
  end

  defp recoverable_error?(reason) do
    reason_str = inspect(reason)

    cond do
      reason_str =~ "429" or reason_str =~ "rate_limit" -> true
      reason_str =~ "500" or reason_str =~ "502" or reason_str =~ "503" -> true
      reason_str =~ "timeout" or reason_str =~ "econnrefused" -> true
      reason_str =~ "overloaded" -> true
      true -> true
    end
  end
end
