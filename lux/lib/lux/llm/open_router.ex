defmodule Lux.LLM.OpenRouter do
  @moduledoc """
  OpenRouter chat completions with Lux tools and response signals.

  Implements `Lux.LLM.call/3`, accepting a map or keyword list. Models use their
  OpenRouter IDs (for example `"openai/gpt-4o-mini"`), or `"openrouter/auto"`.
  `:models` enables server-side fallback routing, and `:provider` passes through
  provider ordering, load balancing, sorting, quantization and price limits.
  Multimodal messages and cache-control blocks can be supplied in `:messages`.

  Responses use `Lux.LLM.ResponseSignal`, like the other providers. Usage and
  billed cost are preserved in metadata; `cost_report/1` aggregates those costs
  without treating missing billing information as zero. `models/1` discovers
  models and prices, and `key_info/1` reports the server's credit and quota limits.
  An optional `:rate_limiter` shares a local HTTP-attempt quota across callers.

  See `guides/openrouter.md` for configuration, errors and examples. Streaming is
  deliberately disabled because Lux's provider interface returns a single signal.
  """
  @behaviour Lux.LLM

  alias Lux.LLM.OpenAI
  alias Lux.LLM.OpenRouter.RateLimiter
  alias Lux.LLM.ResponseSignal
  alias Lux.Signal

  defmodule Config do
    @moduledoc """
    OpenRouter options. See the OpenRouter guide for field descriptions.
    `:api_key` and `:model` also accept `Lux.Config.runtime/3` values.
    """
    @type t :: %__MODULE__{}
    defstruct base_url: "https://openrouter.ai/api/v1",
              api_key: nil,
              model: "openrouter/auto",
              models: nil,
              provider: nil,
              route: nil,
              transforms: nil,
              messages: [],
              temperature: nil,
              top_p: nil,
              max_tokens: nil,
              stop: nil,
              seed: nil,
              user: nil,
              json_response: true,
              json_schema: nil,
              tool_choice: nil,
              http_referer: nil,
              app_title: nil,
              max_retries: 2,
              rate_limiter: nil,
              receive_timeout: 60_000,
              req_options: []
  end

  @type error :: atom() | tuple()

  @doc """
  Sends a prompt with optional Beams, Prisms or Lenses and returns a response signal.

  Defaults come from `config :lux, Lux.LLM.OpenRouter, ...`, with the key also
  falling back to `config :lux, :api_keys, openrouter: ...`.
  HTTP 429 and transient server/transport errors are retried a bounded number of
  times. Req honors `Retry-After` on 429/503, otherwise using exponential backoff.
  Set `max_retries: 0` to disable retries of potentially billable POST requests.
  """
  @impl true
  @spec call(String.t(), list(), map() | keyword() | Config.t()) ::
          {:ok, Signal.t()} | {:error, error()}
  def call(prompt, tools, options \\ %{}) do
    with {:ok, config} <- configure(options),
         :ok <- validate_key(config),
         {:ok, tool_config, allowed_tools} <- prepare_tools(tools),
         {:ok, body} <- request_body(prompt, tool_config, config),
         {:ok, response} <- request(:post, "/chat/completions", config, json: body) do
      response_signal(response, allowed_tools, config)
    end
  end

  @doc "Returns OpenRouter's model catalog, including per-token prices and context limits."
  @spec models(map() | keyword() | Config.t()) :: {:ok, list()} | {:error, error()}
  def models(options \\ %{}), do: get_data("/models", options, false)

  @doc "Returns the API key's usage, remaining credit, spending limit and quota information."
  @spec key_info(map() | keyword() | Config.t()) :: {:ok, map()} | {:error, error()}
  def key_info(options \\ %{}), do: get_data("/key", options, true)

  @doc """
  Summarizes billed USD costs and token counts, grouped by the actual response model.

  `:cost` is the sum of known costs only; `:missing_cost_count` counts responses
  without a numeric cost. Values are taken from the API, never estimated from
  model names. The original `metadata.usage` remains available for billing audits.
  """
  @spec cost_report([Signal.t()]) :: map()
  def cost_report(signals) do
    Enum.reduce(signals, %{cost: 0, missing_cost_count: 0, by_model: %{}}, fn signal, report ->
      usage = signal.metadata[:usage] || %{}
      cost = usage["cost"]
      model = signal.payload[:model]

      totals =
        Map.get(report.by_model, model, %{
          cost: 0,
          requests: 0,
          prompt_tokens: 0,
          completion_tokens: 0
        })

      known_cost = if is_number(cost), do: cost, else: 0

      totals = %{
        cost: totals.cost + known_cost,
        requests: totals.requests + 1,
        prompt_tokens: totals.prompt_tokens + (usage["prompt_tokens"] || 0),
        completion_tokens: totals.completion_tokens + (usage["completion_tokens"] || 0)
      }

      %{
        cost: report.cost + known_cost,
        missing_cost_count: report.missing_cost_count + if(is_number(cost), do: 0, else: 1),
        by_model: Map.put(report.by_model, model, totals)
      }
    end)
  end

  defp configure(options) do
    defaults = Application.get_env(:lux, __MODULE__, []) |> Map.new()
    options = if is_struct(options, Config), do: Map.from_struct(options), else: Map.new(options)
    config = struct!(Config, Map.merge(defaults, options))
    keys = Application.get_env(:lux, :api_keys, [])

    config = %{
      config
      | api_key: Lux.Config.resolve(config.api_key || keys[:openrouter]),
        model: Lux.Config.resolve(config.model)
    }

    cond do
      not is_integer(config.max_retries) or config.max_retries < 0 ->
        {:error, {:invalid_options, :max_retries}}

      not is_list(config.messages) ->
        {:error, {:invalid_options, :messages}}

      not valid_models?(config.models) ->
        {:error, {:invalid_options, :models}}

      not is_binary(config.model) or config.model == "" ->
        {:error, {:invalid_options, :model}}

      true ->
        {:ok, config}
    end
  rescue
    _ in [ArgumentError, KeyError, Protocol.UndefinedError] ->
      {:error, {:invalid_options, :configuration}}
  end

  defp valid_models?(nil), do: true

  defp valid_models?(models) when is_list(models),
    do: models != [] and Enum.all?(models, &is_binary/1)

  defp valid_models?(_), do: false

  defp validate_key(%{api_key: key}) when is_binary(key) and byte_size(key) > 0, do: :ok
  defp validate_key(_), do: {:error, :missing_api_key}

  defp get_data(path, options, authenticated) do
    with {:ok, config} <- configure(options),
         :ok <- if(authenticated, do: validate_key(config), else: :ok),
         {:ok, %{"data" => data}} <- request(:get, path, config, []) do
      validate_data(path, data)
    else
      {:error, _} = error -> error
      _ -> {:error, {:invalid_response, :data}}
    end
  end

  defp validate_data("/models", data) when is_list(data), do: {:ok, data}
  defp validate_data("/key", data) when is_map(data), do: {:ok, data}
  defp validate_data(_, _), do: {:error, {:invalid_response, :data}}

  defp request(method, path, config, options) do
    headers =
      [
        {"authorization", if(config.api_key, do: "Bearer #{config.api_key}")},
        {"http-referer", config.http_referer},
        {"x-title", config.app_title}
      ]
      |> Enum.reject(fn {_, value} -> is_nil(value) end)

    [
      method: method,
      url: String.trim_trailing(config.base_url, "/") <> path,
      headers: headers,
      retry: :transient,
      max_retries: config.max_retries,
      receive_timeout: config.receive_timeout,
      redirect: false
    ]
    |> Keyword.merge(config.req_options)
    |> Keyword.merge(options)
    |> Req.new()
    |> maybe_rate_limit(config.rate_limiter)
    |> Req.request()
    |> case do
      {:ok, %{status: 401}} -> {:error, :invalid_api_key}
      {:ok, %{status: 402}} -> {:error, :insufficient_credits}
      {:ok, %{status: status, body: %{"error" => error}}} -> {:error, {:api_error, status, error}}
      {:ok, %{status: status, body: body}} when status in 200..299 -> {:ok, body}
      {:ok, %{status: status, body: body}} -> {:error, {:http_error, status, body}}
      {:error, %RateLimiter.Error{reason: reason}} -> {:error, reason}
      {:error, error} -> {:error, {:transport_error, error}}
    end
  end

  defp maybe_rate_limit(request, nil), do: request

  defp maybe_rate_limit(request, limiter) do
    adapter = request.adapter

    %{
      request
      | adapter: fn request ->
          case RateLimiter.acquire(limiter) do
            :ok -> invoke_adapter(adapter, request)
            {:error, reason} -> {request, %RateLimiter.Error{reason: reason}}
          end
        end
    }
  end

  defp invoke_adapter(adapter, request) when is_function(adapter, 1), do: adapter.(request)

  defp invoke_adapter({module, function, arguments}, request),
    do: apply(module, function, [request | arguments])

  defp request_body(prompt, tools, config) when is_binary(prompt) do
    messages = config.messages ++ [%{role: "user", content: prompt}]

    body =
      config
      |> Map.from_struct()
      |> Map.take([
        :model,
        :models,
        :provider,
        :route,
        :transforms,
        :temperature,
        :top_p,
        :max_tokens,
        :stop,
        :seed,
        :user
      ])
      |> Enum.reject(fn {_, value} -> is_nil(value) end)
      |> Map.new()
      |> Map.merge(%{messages: messages, stream: false})

    body = if config.models, do: Map.delete(body, :model), else: body

    body =
      if tools == [],
        do: body,
        else: Map.merge(body, %{tools: tools, tool_choice: config.tool_choice || "auto"})

    cond do
      not config.json_response ->
        {:ok, body}

      is_map(config.json_schema) ->
        {:ok,
         Map.put(body, :response_format, %{type: "json_schema", json_schema: config.json_schema})}

      is_atom(config.json_schema) and not is_nil(config.json_schema) ->
        schema = config.json_schema

        {:ok,
         Map.put(body, :response_format, %{
           type: "json_schema",
           json_schema: %{name: schema.name(), schema: schema.schema()}
         })}

      true ->
        body =
          Map.update!(
            body,
            :messages,
            &(&1 ++ [%{role: "system", content: "Reply in JSON format."}])
          )

        {:ok, Map.put(body, :response_format, %{type: "json_object"})}
    end
  end

  defp request_body(_, _, _), do: {:error, {:invalid_options, :prompt}}

  defp prepare_tools(tools) do
    pairs =
      Enum.map(tools, fn tool ->
        view = if is_atom(tool), do: tool.view(), else: tool
        definition = OpenAI.tool_to_function(view)
        module = if is_atom(tool), do: tool, else: Module.safe_concat([view.module_name])
        {definition, {definition.function.name, module}}
      end)

    {definitions, allowed} = Enum.unzip(pairs)
    {:ok, definitions, Map.new(allowed)}
  rescue
    _ in [ArgumentError, UndefinedFunctionError, FunctionClauseError] -> {:error, :invalid_tools}
  end

  defp response_signal(
         %{
           "choices" => [%{"message" => message, "finish_reason" => reason} = choice | _],
           "model" => model
         } = body,
         tools,
         config
       )
       when is_map(message) and is_binary(model) and is_binary(reason) do
    with {:ok, content} <- parse_content(message["content"], config),
         :ok <- validate_usage(body["usage"]),
         {:ok, results} <- execute_tools(message["tool_calls"], tools) do
      %{
        schema_id: ResponseSignal,
        payload: %{
          content: content,
          model: body["model"],
          finish_reason: choice["finish_reason"],
          tool_calls: message["tool_calls"],
          tool_calls_results: results
        },
        metadata: %{
          id: body["id"],
          created: body["created"],
          usage: body["usage"],
          cost: get_in(body, ["usage", "cost"]),
          provider: body["provider"]
        }
      }
      |> Signal.new()
      |> ResponseSignal.validate()
    end
  end

  defp response_signal(_, _, _), do: {:error, {:invalid_response, :choices}}

  defp validate_usage(nil), do: :ok
  defp validate_usage(usage) when is_map(usage), do: :ok
  defp validate_usage(_), do: {:error, {:invalid_response, :usage}}

  defp parse_content(nil, _), do: {:ok, nil}
  defp parse_content(content, %{json_response: false}) when is_binary(content), do: {:ok, content}

  defp parse_content(content, _) when is_binary(content) do
    case Jason.decode(content) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, {:invalid_response, :json_content}}
    end
  end

  defp parse_content(_, _), do: {:error, {:invalid_response, :content}}

  defp execute_tools(nil, _), do: {:ok, nil}

  defp execute_tools(calls, allowed) when is_list(calls) do
    Enum.reduce_while(calls, {:ok, []}, fn call, {:ok, results} ->
      with %{"function" => %{"name" => name, "arguments" => arguments}} <- call,
           {:ok, module} <- Map.fetch(allowed, name),
           {:ok, params} when is_map(params) <- decode_arguments(arguments),
           result <- OpenAI.execute_tool(module, params, tool_context(module)) do
        case result do
          {:ok, value} -> {:cont, {:ok, [value | results]}}
          {:ok, value, _log} -> {:cont, {:ok, [value | results]}}
          {:error, _} = error -> {:halt, error}
          {:error, reason, _log} -> {:halt, {:error, reason}}
          _ -> {:halt, {:error, :invalid_tool_result}}
        end
      else
        _ -> {:halt, {:error, :invalid_tool_call}}
      end
    end)
    |> case do
      {:ok, results} -> {:ok, Enum.reverse(results)}
      error -> error
    end
  end

  defp execute_tools(_, _), do: {:error, :invalid_tool_call}

  defp tool_context(module), do: if(Lux.beam?(module), do: [], else: nil)

  defp decode_arguments(arguments) when is_binary(arguments), do: Jason.decode(arguments)
  defp decode_arguments(_), do: {:error, :invalid_arguments}
end
