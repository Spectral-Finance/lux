# LLM Provider Abstraction Layer

Lux ships with several LLM providers (`Lux.LLM.OpenAI`, `Lux.LLM.Anthropic`,
`Lux.LLM.TogetherAI`, `Lux.LLM.Mira`), all implementing the same
`Lux.LLM` behaviour. On top of that, three small modules turn them into a
single, provider-agnostic interface:

| Module | Responsibility |
| --- | --- |
| `Lux.LLM.Provider` | Metadata for one provider: models, capabilities, pricing, cost estimation |
| `Lux.LLM.Registry` | Provider registry + automatic model selection |
| `Lux.LLM.Fallback` | Calls across an ordered chain with retries, fallback and telemetry |

## Selecting a provider

Selection is capability-based and cost-aware, driven by criteria instead of
hard-coded provider names:

```elixir
alias Lux.LLM.Registry

{:ok, %{provider: provider, model: model}} =
  Registry.select(%{capability: :tools, prefer: :cheap})
```

Supported criteria:

* `:provider` - restrict to a provider name (`:openai`, `:anthropic`, ...)
* `:model` - restrict to an exact model id
* `:capability` - require `:text`, `:vision`, `:tools`, `:json_schema` or `:streaming`
* `:prefer` - `:cheap`, `:default` (default) or `:smart`
* `:max_cost_per_1k` - budget ceiling; models without pricing metadata are
  excluded because an unknown price cannot be trusted against a budget

Built-in provider metadata is derived from application config:

```elixir
config :lux, :open_ai_models,
  cheapest: "gpt-4o-mini",
  default: "gpt-4o-mini",
  smartest: "gpt-4o"
```

## Calling with automatic fallback

```elixir
{:ok, response, stats} =
  Lux.LLM.Fallback.call("Summarise this", tools,
    select: %{capability: :tools, prefer: :cheap},
    retries: 1,
    provider_opts: %{temperature: 0.2}
  )
```

or with an explicit chain:

```elixir
{:ok, response, stats} =
  Lux.LLM.Fallback.call("Summarise this", tools,
    chain: [:openai, {:anthropic, "claude-3-sonnet-20240229"}, :together]
  )
```

* Retryable errors (rate limits, timeouts, 5xx, connection failures) are
  retried on the same provider up to `:retries` times, then the next provider
  is tried.
* Permanent errors (401, 400, unknown model) are not retried: the request
  itself is wrong, so the chain moves on immediately.
* `stats` reports every attempt (`provider`, `model`, `error`,
  `classification`, `duration_ms`, `cost`), how many providers were tried,
  total elapsed time and the estimated cost of the call.

```elixir
stats.estimated_cost     #=> 0.304 (USD) when pricing metadata is configured
stats.providers_tried    #=> 2
hd(stats.attempts).error #=> "503 service unavailable"
```

## Registering your own provider

Any module implementing the `Lux.LLM` behaviour can be registered at runtime:

```elixir
alias Lux.LLM.{Provider, Registry}

Registry.register(%{
  name: :local,
  module: MyApp.LocalLLM,
  default_model: "llama-3.1-8b-instruct",
  models: %{
    "llama-3.1-8b-instruct" => %{
      tier: :cheap,
      input_cost_per_1k: 0.0,
      output_cost_per_1k: 0.0,
      context_window: 128_000,
      capabilities: [:text, :tools]
    }
  }
})

Registry.unregister(:local)  # remove it again
Registry.reset()             # drop all runtime registrations
```

## Cost tracking

`Lux.LLM.Provider.estimate_cost/4` estimates spend from prompt/completion
length (~4 characters per token) and the model's `input_cost_per_1k` /
`output_cost_per_1k` metadata. Pricing is deliberately not hard-coded: set it
where you maintain your price list (config, a registry override, or a custom
provider entry) and the fallback stats pick it up automatically.
