defmodule Lux.LLM.Registry do
  @moduledoc """
  Registry of LLM providers with capability-based, cost-aware model selection.

  Built-in providers (`OpenAI`, `Anthropic`, `TogetherAI`, `Mira`) are derived
  from application config (`:open_ai_models`, `:anthropic_models`,
  `:together_ai_models`, `:mira_models`); additional providers can be
  registered at runtime with `register/1`.

  ## Example

      iex> {:ok, %{provider: provider, model: model}} =
      ...>   Lux.LLM.Registry.select(%{capability: :tools, prefer: :cheap})
      iex> provider.name
      :openai
  """

  alias Lux.LLM.Provider

  @builtin [
    {:openai, Lux.LLM.OpenAI, :open_ai_models},
    {:anthropic, Lux.LLM.Anthropic, :anthropic_models},
    {:together, Lux.LLM.TogetherAI, :together_ai_models},
    {:mira, Lux.LLM.Mira, :mira_models}
  ]

  @overrides_key :llm_providers

  @type criteria :: %{
          optional(:provider) => atom(),
          optional(:model) => String.t(),
          optional(:capability) => Provider.capability(),
          optional(:prefer) => Provider.tier(),
          optional(:max_cost_per_1k) => number()
        }

  @type selection :: %{provider: Provider.t(), model: String.t()}

  @doc "All known providers: registered overrides win over built-ins."
  @spec list() :: [Provider.t()]
  def list do
    overrides = overrides()

    overrides ++
      Enum.reject(defaults(), fn default ->
        Enum.any?(overrides, &(&1.name == default.name))
      end)
  end

  @doc "Provider metadata for `name`, or `{:error, :not_found}`."
  @spec fetch(atom()) :: {:ok, Provider.t()} | {:error, :not_found}
  def fetch(name) do
    case Enum.find(list(), &(&1.name == name)) do
      nil -> {:error, :not_found}
      provider -> {:ok, provider}
    end
  end

  @doc "Adds or replaces a provider entry."
  @spec register(Provider.t() | map()) :: :ok
  def register(%Provider{} = provider) do
    overrides = Enum.reject(overrides(), &(&1.name == provider.name))
    Application.put_env(:lux, @overrides_key, overrides ++ [provider])
    :ok
  end

  def register(attrs) when is_map(attrs), do: register(Provider.new(attrs))

  @doc "Removes a registered (non-built-in) provider."
  @spec unregister(atom()) :: :ok
  def unregister(name) do
    Application.put_env(:lux, @overrides_key, Enum.reject(overrides(), &(&1.name == name)))
    :ok
  end

  @doc "Drops all runtime registrations."
  @spec reset() :: :ok
  def reset do
    Application.delete_env(:lux, @overrides_key)
    :ok
  end

  @doc """
  Picks the best provider/model pair for `criteria`.

  Supported criteria:

  * `:provider` - restrict to a provider name
  * `:model` - restrict to an exact model id
  * `:capability` - require the model to advertise it (e.g. `:tools`, `:vision`)
  * `:prefer` - `:cheap`, `:default` or `:smart` (default `:default`)
  * `:max_cost_per_1k` - exclude models priced above it (unpriced models are
    excluded too: an unknown price is not a safe bet for a budget)

  Returns `{:ok, %{provider: ..., model: ...}}` or `{:error, reason}` where
  reason is `:not_found` or `{:unsupported_capability, capability}`.
  """
  @spec select(criteria()) :: {:ok, selection()} | {:error, term()}
  def select(criteria \\ %{}) do
    case chain(criteria) do
      [best | _] -> {:ok, best}
      [] -> no_match(criteria)
    end
  end

  @doc "Like `select/1` but raises on error."
  @spec select!(criteria()) :: selection()
  def select!(criteria \\ %{}) do
    case select(criteria) do
      {:ok, selection} ->
        selection

      {:error, reason} ->
        raise ArgumentError, "no provider matches #{inspect(criteria)}: #{inspect(reason)}"
    end
  end

  @doc """
  Ordered candidate list for `criteria`: best match first.

  Used as the fallback chain by `Lux.LLM.Fallback`.
  """
  @spec chain(criteria()) :: [selection()]
  def chain(criteria \\ %{}) do
    list()
    |> Enum.flat_map(&candidate_models(&1, criteria))
    |> Enum.filter(&within_budget?(&1, criteria))
    |> Enum.sort_by(&sort_key(&1, criteria))
    |> Enum.map(fn {provider, model} -> %{provider: provider, model: model} end)
  end

  defp candidate_models(provider, criteria) do
    if criteria[:provider] && criteria[:provider] != provider.name do
      []
    else
      provider.models
      |> Enum.map(fn {model, _info} -> {provider, model} end)
      |> Enum.filter(fn {_provider, model} ->
        (is_nil(criteria[:model]) or criteria[:model] == model) and
          (is_nil(criteria[:capability]) or
             Provider.supports?(provider, criteria[:capability], model))
      end)
    end
  end

  defp within_budget?({provider, model}, %{max_cost_per_1k: max}) do
    case Provider.cost_per_1k(provider, model) do
      # unpriced models are excluded when a budget is requested
      nil -> false
      cost -> cost <= max
    end
  end

  defp within_budget?(_candidate, _criteria), do: true

  defp sort_key({provider, model}, criteria) do
    {tier_rank(provider, model, criteria), cost_or_inf(provider, model), provider.priority}
  end

  defp tier_rank(provider, model, criteria) do
    prefer = criteria[:prefer] || :default

    tier =
      case Provider.model_info(provider, model) do
        nil -> :default
        info -> info.tier
      end

    case prefer do
      :cheap -> %{cheap: 0, default: 1, smart: 2}
      :smart -> %{smart: 0, default: 1, cheap: 2}
      _ -> %{default: 0, cheap: 1, smart: 2}
    end
    |> Map.fetch!(tier)
  end

  defp cost_or_inf(provider, model) do
    Provider.cost_per_1k(provider, model) || :infinity
  end

  defp no_match(%{capability: capability}) do
    supported? =
      Enum.any?(list(), fn provider ->
        Enum.any?(provider.models, fn {model, _} ->
          Provider.supports?(provider, capability, model)
        end)
      end)

    if supported?, do: {:error, :not_found}, else: {:error, {:unsupported_capability, capability}}
  end

  defp no_match(_criteria), do: {:error, :not_found}

  @doc "Built-in providers derived from application config."
  @spec defaults() :: [Provider.t()]
  def defaults do
    Enum.map(@builtin, fn {name, module, config_key} ->
      build(name, module, Application.get_env(:lux, config_key, []))
    end)
  end

  defp build(name, module, config) when is_list(config) do
    config = Map.new(config)

    default_model =
      config[:default] || config[:cheapest] || config_default_model(module) ||
        raise "no default model configured for #{inspect(module)}"

    models =
      config
      |> model_names(default_model)
      |> Map.new(fn model -> {model, model_metadata(model, config, default_model)} end)

    Provider.new(%{
      name: name,
      module: module,
      default_model: default_model,
      models: models
    })
  end

  defp model_names(config, default_model) do
    configured =
      [config[:cheapest], config[:default], config[:smartest]] ++
        List.wrap(config[:available])

    configured
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> case do
      [] -> [default_model]
      names -> names
    end
  end

  defp model_metadata(model, config, default_model) do
    %{
      tier: tier_for(model, config, default_model),
      capabilities: [:text, :tools] ++ vision_capability(model)
    }
  end

  defp tier_for(model, config, default_model) do
    cond do
      model == config[:cheapest] -> :cheap
      model == config[:smartest] -> :smart
      model =~ ~r/(mini|haiku|nano|\d+b\b)/i -> :cheap
      model =~ ~r/(opus|large|405b)/i -> :smart
      String.starts_with?(model, "gpt-4") and not String.contains?(model, "mini") -> :smart
      model == default_model -> :default
      true -> :default
    end
  end

  defp vision_capability(model) do
    if model =~ ~r/(gpt-4o|gpt-5|claude|vision)/i, do: [:vision], else: []
  end

  defp config_default_model(module) do
    config_module = Module.concat(module, Config)

    if Code.ensure_loaded?(config_module) and function_exported?(config_module, :__struct__, 0) do
      Map.get(struct(config_module), :model)
    end
  end

  defp overrides do
    Application.get_env(:lux, @overrides_key, [])
  end
end
