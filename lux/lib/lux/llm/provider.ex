defmodule Lux.LLM.Provider do
  @moduledoc """
  Universal LLM Provider Behaviour defining the contract for all upstream services
  in Lux, with response normalization across native %Lux.LLM.Response{} and %Lux.Signal{}.
  """

  @type capability :: :tool_calling | :streaming | :structured_output | :vision | :json_mode
  @type options :: map() | keyword()
  @type tools :: [Lux.Prism.t() | Lux.Beam.t() | Lux.Lens.t()]

  @type metadata :: %{
          optional(:provider) => atom(),
          optional(:model) => String.t(),
          optional(:latency_ms) => non_neg_integer(),
          optional(:usage) => %{
            prompt_tokens: non_neg_integer(),
            completion_tokens: non_neg_integer(),
            total_tokens: non_neg_integer()
          },
          optional(:cost_usd) => float()
        }

  @type normalized_response :: %{
          content: term(),
          tool_calls: list(),
          finish_reason: String.t() | nil,
          raw: struct(),
          metadata: metadata()
        }

  @callback call(prompt :: String.t(), tools :: tools(), options :: options()) ::
              {:ok, struct()} | {:error, term()}

  @callback capabilities() :: [capability()]
  @callback default_model() :: String.t()
  @callback cost_per_1m_tokens() :: %{input: float(), output: float()}

  @optional_callbacks capabilities: 0, default_model: 0, cost_per_1m_tokens: 0

  @doc """
  Normalizes responses returned by either %Lux.LLM.Response{} (e.g. Anthropic)
  or %Lux.Signal{} (e.g. OpenAI, TogetherAI, Mira).
  """
  def normalize_response({:ok, %Lux.LLM.Response{} = resp}, provider_name, opts) do
    content = resp.content
    tool_calls = resp.tool_calls || []

    {:ok,
     %{
       content: content,
       tool_calls: tool_calls,
       finish_reason: resp.finish_reason,
       raw: resp,
       metadata: %{
         provider: provider_name,
         model: get_opt(opts, :model, "unknown"),
         usage: %{prompt_tokens: 0, completion_tokens: 0, total_tokens: 0}
       }
     }}
  end

  def normalize_response({:ok, %Lux.Signal{payload: payload, metadata: meta} = signal}, provider_name, opts) do
    content = Map.get(payload, :content)
    tool_calls = Map.get(payload, :tool_calls) || []
    finish_reason = Map.get(payload, :finish_reason)
    usage = normalize_usage(Map.get(meta, :usage))

    {:ok,
     %{
       content: content,
       tool_calls: tool_calls,
       finish_reason: finish_reason,
       raw: signal,
       metadata: %{
         provider: provider_name,
         model: Map.get(payload, :model) || get_opt(opts, :model, "unknown"),
         usage: usage
       }
     }}
  end

  def normalize_response({:error, _} = error, _provider_name, _opts), do: error

  def normalize_response(other, provider_name, _opts) do
    {:ok, %{content: other, tool_calls: [], finish_reason: "stop", raw: other, metadata: %{provider: provider_name}}}
  end

  defp normalize_usage(%{"prompt_tokens" => p, "completion_tokens" => c, "total_tokens" => t}) do
    %{prompt_tokens: p || 0, completion_tokens: c || 0, total_tokens: t || 0}
  end

  defp normalize_usage(%{prompt_tokens: p, completion_tokens: c, total_tokens: t}) do
    %{prompt_tokens: p || 0, completion_tokens: c || 0, total_tokens: t || 0}
  end

  defp normalize_usage(_), do: %{prompt_tokens: 0, completion_tokens: 0, total_tokens: 0}

  defp get_opt(opts, key, default) when is_map(opts), do: Map.get(opts, key, default)
  defp get_opt(opts, key, default) when is_list(opts), do: Keyword.get(opts, key, default)
  defp get_opt(_, _key, default), do: default
end
