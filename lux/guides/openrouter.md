# OpenRouter

`Lux.LLM.OpenRouter` implements the same `call(prompt, tools, options)` interface
and `Lux.LLM.ResponseSignal` format as the existing LLM providers. It uses the
OpenRouter chat completions API directly through Req; no additional dependency
or OpenAI account is needed.

## Configure and call

Keep your key in runtime configuration, outside source control:

```elixir
# config/runtime.exs in your application
config :lux, Lux.LLM.OpenRouter,
  api_key: System.fetch_env!("OPENROUTER_API_KEY"),
  model: "openai/gpt-4o-mini",
  http_referer: "https://your-app.example",
  app_title: "My Lux application"
```

Alternatively configure `config :lux, :api_keys, openrouter: ...`, or pass the key
per call. Per-call options override module configuration and accept maps, keyword
lists, or `%Lux.LLM.OpenRouter.Config{}`. A Config struct supplies all its defaults;
use a map or keyword list to override only selected module defaults. The key and
model support `Lux.Config.runtime/3` references.

```elixir
alias Lux.LLM.OpenRouter

{:ok, signal} = OpenRouter.call("Return the capital of France as JSON", [], %{
  model: "openai/gpt-4o-mini",
  max_tokens: 100
})

signal.payload.content  # decoded JSON object
signal.payload.model    # actual model selected by OpenRouter
signal.metadata.usage   # full API token/cost accounting, including cache details
signal.metadata.cost    # billed API cost when available; otherwise nil
```

The default model is `"openrouter/auto"`. Any current OpenRouter model ID is
accepted, rather than relying on a hard-coded catalog. Model availability and
pricing are controlled by OpenRouter; use `OpenRouter.models/1` to discover them.

JSON object output is requested by default, consistent with Lux's existing
OpenAI provider. Set `json_response: false` to receive plain text in
`signal.payload.content`. The common response schema accepts both text and JSON
objects. `json_schema` accepts an OpenRouter JSON-schema wrapper
(`%{name: ..., strict: true, schema: ...}`), or a Lux signal schema module.
Schema output must be an object to fit the common response schema. A model must
support the requested output format; `provider: %{require_parameters: true}` can
restrict routing to suitable providers.

To select this provider for the `Lux.LLM` facade, configure it before compiling:

```elixir
config :lux, Lux.LLM, default_module: Lux.LLM.OpenRouter
```

## Model fallback, provider routing and cost optimization

```elixir
{:ok, signal} = OpenRouter.call("Summarize this document as JSON", [], [
  models: ["openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet"],
  route: "fallback",
  provider: %{
    sort: "price",
    allow_fallbacks: true,
    require_parameters: true,
    quantizations: ["fp16", "bf16"],
    max_price: %{prompt: 1, completion: 3}
  },
  max_tokens: 300,
  transforms: ["middle-out"]
])
```

When `models` is supplied it replaces `model` in the request; OpenRouter performs
the fallback routing. Omit `models` to use a single model or `openrouter/auto`.
`provider` is forwarded unchanged, supporting OpenRouter's provider load balancing,
`order`, `only`, `ignore`, `sort`, quantization, data policies and price ceilings.
Provider `max_price` values use OpenRouter's USD-per-million-token units, while
model catalog `pricing` values are per token. Provider and model routing remain
server-side so catalog changes do not require a Lux release.

The client forwards `temperature`, `top_p`, `max_tokens`, `stop`, `seed` and `user`
when supplied. Unsupported model parameters may be rejected by OpenRouter.

## History, multimodal inputs and prompt caching

The `messages` list precedes the new user prompt and is forwarded intact. Both
atom and string keys are accepted by the JSON encoder. This supports conversation
history, multimodal content and model-specific cache control:

```elixir
OpenRouter.call("Answer using the context above", [], %{
  messages: [%{
    role: "system",
    content: [%{
      type: "text",
      text: "Long reusable context goes here",
      cache_control: %{type: "ephemeral"}
    }]
  }]
})
```

Cache support and discounts vary by provider. Cache accounting is retained in
`signal.metadata.usage`; the client does not assume a cache hit or estimate a discount.

## Lux tools

Pass Beam, Prism or Lens modules, or their `.view()` structs:

```elixir
OpenRouter.call("Look up the weather as JSON", [MyApp.WeatherLens], %{
  model: "openai/gpt-4o-mini",
  tool_choice: "auto"
})
```

Tool definitions use the existing Lux OpenAI-compatible conversion. Only the
tools offered on that call can be executed. Invalid tool names or argument JSON
return `{:error, :invalid_tool_call}`. Successful results retain the API's tool
call order in `signal.payload.tool_calls_results`; tool errors are propagated.
As with the existing providers, this executes one response's tools and returns
their results; it does not initiate an additional conversational tool loop.

`tool_choice` accepts the OpenRouter wire format: `"auto"`, `"none"`, `"required"`,
or `%{type: "function", function: %{name: "MyApp_WeatherLens"}}`. Tools are omitted
when the tool list is empty. Tools require a model/provider that supports them.

## Quotas, rate limiting and retries

```elixir
{:ok, limits} = OpenRouter.key_info()
limits["usage"]
limits["limit"]
limits["limit_remaining"]

{:ok, models} = OpenRouter.models() # public endpoint; no key required
```

`key_info/1` requests `/api/v1/key` and returns the current server data unchanged,
including any credit, reset, free-tier or rate-limit fields. OpenRouter enforces
account quotas. Use its key spending limit to enforce an account budget and
`max_tokens`/provider price limits to constrain request costs. Checking remaining
credit is informational, not an atomic local reservation across concurrent callers.

Rate-limit responses (429), transient server responses (408, 500, 502, 503, 504)
and transient transport failures use Req's `:transient` retry policy. The default
is at most two retries (three attempts). For 429/503, `Retry-After` is honored;
otherwise delays are exponential (1 second, then 2 seconds). Other client errors,
including invalid keys and exhausted credits, are returned immediately. HTTP
redirects are disabled. `receive_timeout` defaults to 60 seconds per attempt.

Retries of POST requests can result in additional billed generations if an
earlier generation succeeded before a connection failed. Set `max_retries: 0`
when that risk is unacceptable.

For a shared local request quota, start the optional limiter under your
application's supervisor and configure its name (or pass its PID per call):

```elixir
# Add to your supervision tree:
{Lux.LLM.OpenRouter.RateLimiter,
 name: MyApp.OpenRouterQuota, limit: 20, interval: 60_000}

# Module configuration, or a per-call option:
config :lux, Lux.LLM.OpenRouter, rate_limiter: MyApp.OpenRouterQuota
```

This permits 20 HTTP attempts per fixed 60-second window across all callers
sharing that process. Retries and catalog/key queries consume permits too.
Excess attempts return `{:error, {:rate_limited, retry_after_ms}}` before sending
HTTP; callers can schedule their own retry after that delay. The limiter does
not sleep or spawn a timer for each caller. A missing configured limiter returns
`:rate_limiter_unavailable`, rather than silently sending unthrottled traffic.
The default `rate_limiter: nil` leaves quotas entirely to OpenRouter. Use separate
limiter processes for separate keys; no credentials are stored in limiter state.

## Cost reports

```elixir
report = OpenRouter.cost_report([signal])
report.cost                # sum of known API costs, in USD credits
report.missing_cost_count  # responses missing a numeric billed cost
report.by_model            # requests, tokens and known cost per actual model
```

Costs come from `usage.cost`, not token-count estimates or a static price table.
The full usage object, including upstream and cached-token details, remains on
each signal. Missing costs are counted explicitly; a report with missing costs
is incomplete. Aggregated numeric costs use ordinary Elixir arithmetic and are
intended for application reporting, not an exact-decimal financial ledger.

## Errors

Functions return `{:ok, result}` or `{:error, reason}`. Common reasons:

| Reason | Meaning |
| --- | --- |
| `:missing_api_key` | Authenticated call has no configured key |
| `:invalid_api_key` | HTTP 401 |
| `:insufficient_credits` | HTTP 402; add credit or adjust the account limit outside Lux |
| `{:api_error, status, error}` | OpenRouter error object, including errors in HTTP 200 bodies |
| `{:http_error, status, body}` | Other HTTP error without a structured API error |
| `{:transport_error, exception}` | Transport failure after the retry policy finishes |
| `{:invalid_response, field}` | Missing choices/data or malformed content |
| `{:invalid_options, field}` | Invalid local configuration |
| `:invalid_tools`, `:invalid_tool_call` | Unsupported tools or invalid model-supplied tool calls |
| `{:rate_limited, retry_after_ms}` | Shared local request quota is exhausted |
| `:rate_limiter_unavailable` | Configured local quota process is not running |

Lux tool errors and common signal validation errors are also returned. No API
keys are logged by this client. Application code should avoid logging request
options or entire HTTP requests.

## Tests

From `lux/`, with the normal project dependencies installed:

```sh
mix test --include unit test/unit/lux/llm/open_router_test.exs test/unit/lux/llm/open_router_rate_limiter_test.exs test/unit/lux/llm/open_ai_test.exs
mix test --include integration test/integration/open_router_test.exs
```

Unit tests use `Req.Test`. Integration tests use a separate loopback Bandit
server per test and the real Req/Finch transport; they require no keys, external
network access or paid API calls. They exercise catalog/credit/chat flows,
`Retry-After`, recovery, retry exhaustion and non-retryable failures. These tests
verify the documented protocol locally; they do not assert live model availability.

For advanced transport configuration or tests, `req_options` accepts Req options
(for example `plug: {Req.Test, MyTest}`). `base_url` can point to a test server;
the default is `https://openrouter.ai/api/v1`. Transport overrides are trusted
application configuration and can override the default timeout/retry policy.

Streaming is not implemented because Lux's current provider interface produces
a single response signal.

## API references

- [Chat API](https://openrouter.ai/docs/api/reference/overview)
- [Provider routing](https://openrouter.ai/docs/guides/routing/provider-selection)
- [Model fallbacks](https://openrouter.ai/docs/guides/routing/model-fallbacks)
- [Usage accounting](https://openrouter.ai/docs/cookbook/administration/usage-accounting)
