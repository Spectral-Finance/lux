defmodule Lux.LLM.Fallback do
  @moduledoc """
  Calls an LLM through an ordered chain of providers with automatic fallback.

  Each candidate comes from `Lux.LLM.Registry.chain/1` (or an explicit
  `:chain`). When a call fails, the next candidate is tried; retryable errors
  (timeouts, rate limits, 5xx) are retried on the same provider up to
  `:retries` times before moving on, while permanent errors (bad request, auth)
  move on immediately.

  Every call returns per-attempt telemetry: provider, model, error,
  classification and duration, plus an estimated cost when pricing metadata is
  configured.

  ## Example

      {:ok, response, stats} =
        Lux.LLM.Fallback.call("Hello", [],
          select: %{capability: :tools, prefer: :cheap},
          retries: 1,
          provider_opts: %{temperature: 0.2}
        )

  Returns `{:ok, %Lux.LLM.Response{}, stats}` or `{:error, reason, stats}`.
  """

  alias Lux.LLM.Provider
  alias Lux.LLM.Registry

  @type attempt :: %{
          provider: atom(),
          model: String.t(),
          error: term() | nil,
          classification: :ok | :retryable | :permanent,
          duration_ms: non_neg_integer(),
          cost: float() | nil
        }

  @type stats :: %{
          attempts: [attempt()],
          providers_tried: non_neg_integer(),
          total_duration_ms: non_neg_integer(),
          estimated_cost: float() | nil
        }

  @retryable_patterns [
    "rate.?limit",
    "too many requests",
    "timed? ?out",
    "timeout",
    "overloaded",
    "service.?unavailable",
    "\\b50[234]\\b",
    "\\b529\\b",
    "econnrefused|econnreset|closed|nxdomain",
    "temporary failure|try again"
  ]

  @permanent_patterns [
    "\\b401\\b",
    "unauthori[sz]ed",
    "invalid api key|incorrect api key",
    "\\b400\\b",
    "bad request|invalid request",
    "model .* not found|unknown model",
    "\\b404\\b"
  ]

  @doc """
  Performs a call across the fallback chain.

  Options:

  * `:chain` - explicit `[:openai, {:anthropic, "claude-3-sonnet-20240229"}]`
    list; takes precedence over `:select`
  * `:select` - criteria forwarded to `Lux.LLM.Registry.chain/1`
  * `:retries` - retryable-error retries per provider (default `0`)
  * `:provider_opts` - options merged into every provider call
  """
  @spec call(String.t(), term(), keyword() | map()) ::
          {:ok, Lux.LLM.Response.t(), stats()} | {:error, term(), stats()}
  def call(prompt, tools, opts \\ []) do
    opts = Provider.normalize_opts(opts)
    started_at = now()

    case build_chain(opts) do
      {:ok, chain} ->
        run(chain, prompt, tools, opts, [], started_at)

      {:error, reason} ->
        {:error, reason, empty_stats(started_at)}
    end
  end

  @doc """
  Classifies an error as `:retryable` (worth retrying / trying the next
  provider) or `:permanent` (a request problem a retry will not fix).
  """
  @spec classify(term()) :: :retryable | :permanent
  def classify(error) when is_binary(error) do
    cond do
      matches?(@permanent_patterns, error) -> :permanent
      matches?(@retryable_patterns, error) -> :retryable
      true -> :retryable
    end
  end

  def classify(_error), do: :retryable

  # Patterns are kept as strings and compiled on use: module attributes cannot
  # hold compiled regexes on every Erlang/Elixir combination Lux supports.
  defp matches?(patterns, error) do
    Enum.any?(patterns, &Regex.match?(Regex.compile!(&1, "i"), error))
  end

  defp build_chain(opts) do
    case opts[:chain] do
      nil ->
        {:ok, Registry.chain(opts[:select] || %{})}

      names when is_list(names) ->
        explicit_chain(names)

      other ->
        {:error, {:invalid_chain, other}}
    end
  end

  defp explicit_chain(names) do
    case Enum.flat_map(names, &resolve_candidate/1) do
      [] -> {:error, :no_providers_available}
      chain -> {:ok, chain}
    end
  end

  defp resolve_candidate({name, model}) do
    case Registry.fetch(name) do
      {:ok, provider} -> [%{provider: provider, model: model}]
      {:error, _} -> []
    end
  end

  defp resolve_candidate(name) do
    case Registry.fetch(name) do
      {:ok, provider} -> [%{provider: provider, model: provider.default_model}]
      {:error, _} -> []
    end
  end

  defp run([], _prompt, _tools, _opts, attempts, started_at) do
    last_error = attempts |> List.last() |> Map.get(:error)
    {:error, last_error || :all_providers_failed, stats(attempts, started_at)}
  end

  defp run(
         [%{provider: provider, model: model} | rest],
         prompt,
         tools,
         opts,
         attempts,
         started_at
       ) do
    retries = opts[:retries] || 0

    {result, attempts} =
      call_with_retries(provider, model, prompt, tools, opts, retries, attempts)

    case result do
      {:ok, response} ->
        {:ok, response, stats(attempts, started_at)}

      {:error, _error} ->
        run(rest, prompt, tools, opts, attempts, started_at)
    end
  end

  defp call_with_retries(provider, model, prompt, tools, opts, retries_left, attempts) do
    started = now()

    call_opts =
      opts
      |> Map.get(:provider_opts, %{})
      |> Provider.normalize_opts()
      |> Map.put_new(:model, model)

    result = provider.module.call(prompt, tools, call_opts)
    attempts = attempts ++ [attempt(provider, model, result, prompt, started)]

    case {result, retries_left} do
      {{:error, error}, left} when left > 0 ->
        if classify(error) == :retryable do
          call_with_retries(provider, model, prompt, tools, opts, left - 1, attempts)
        else
          {{:error, error}, attempts}
        end

      _ ->
        {result, attempts}
    end
  end

  defp attempt(provider, model, result, prompt, started) do
    {error, classification, cost} =
      case result do
        {:ok, response} ->
          content = Map.get(response, :content)
          {nil, :ok, Provider.estimate_cost(provider, model, prompt, content)}

        {:error, error} ->
          {error, classify(error), nil}
      end

    %{
      provider: provider.name,
      model: model,
      error: error,
      classification: classification,
      duration_ms: now() - started,
      cost: cost
    }
  end

  defp stats(attempts, started_at) do
    %{
      attempts: attempts,
      providers_tried: attempts |> Enum.map(& &1.provider) |> Enum.uniq() |> length(),
      total_duration_ms: now() - started_at,
      estimated_cost: estimated_cost(attempts)
    }
  end

  defp empty_stats(started_at) do
    stats([], started_at)
  end

  defp estimated_cost(attempts) do
    costs = Enum.map(attempts, & &1.cost) |> Enum.reject(&is_nil/1)

    case costs do
      [] -> nil
      costs -> Enum.sum(costs)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
