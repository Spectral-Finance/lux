defmodule Lux.LLM.Provider do
  @moduledoc """
  Declarative metadata for a single LLM provider.

  A provider entry pairs a module that implements the `Lux.LLM` behaviour with
  the models it exposes, their capabilities and (optionally) their pricing, so
  callers can select and fall back between providers without hard-coding
  provider details at the call site.

  ## Example

      provider = %Lux.LLM.Provider{
        name: :openai,
        module: Lux.LLM.OpenAI,
        default_model: "gpt-4o-mini",
        models: %{
          "gpt-4o-mini" => %{
            tier: :cheap,
            input_cost_per_1k: 0.15,
            output_cost_per_1k: 0.6,
            context_window: 128_000,
            capabilities: [:text, :tools]
          }
        }
      }

      Lux.LLM.Provider.supports?(provider, :tools, "gpt-4o-mini")
      #=> true
  """

  @type capability :: :text | :vision | :tools | :json_schema | :streaming
  @type tier :: :cheap | :default | :smart

  @type model_info :: %{
          tier: tier(),
          input_cost_per_1k: float() | nil,
          output_cost_per_1k: float() | nil,
          context_window: pos_integer() | nil,
          capabilities: [capability()]
        }

  @type t :: %__MODULE__{
          name: atom(),
          module: module(),
          default_model: String.t(),
          models: %{optional(String.t()) => model_info()},
          priority: non_neg_integer()
        }

  defstruct [:name, :module, :default_model, models: %{}, priority: 100]

  @default_model_info %{
    tier: :default,
    input_cost_per_1k: nil,
    output_cost_per_1k: nil,
    context_window: nil,
    capabilities: [:text, :tools]
  }

  @doc """
  Builds a provider, normalising partial model metadata.

  Unknown model metadata keys default to `nil`/`:text, :tools` so callers only
  provide what they know.
  """
  @spec new(map()) :: t()
  def new(attrs) when is_map(attrs) do
    models =
      attrs
      |> Map.get(:models, %{})
      |> Enum.map(fn {model, info} -> {model, normalize_model_info(info)} end)
      |> Map.new()

    struct!(__MODULE__, Map.put(attrs, :models, models))
  end

  defp normalize_model_info(info) do
    Map.merge(@default_model_info, Map.new(info))
  end

  @doc "Returns the metadata for `model`, falling back to the default model."
  @spec model_info(t(), String.t() | nil) :: model_info() | nil
  def model_info(%__MODULE__{} = provider, model \\ nil) do
    model = model || provider.default_model
    Map.get(provider.models, model)
  end

  @doc "Returns the capabilities of `model`, or `[]` when unknown."
  @spec capabilities(t(), String.t() | nil) :: [capability()]
  def capabilities(%__MODULE__{} = provider, model \\ nil) do
    case model_info(provider, model) do
      nil -> []
      info -> info.capabilities
    end
  end

  @doc "Whether `model` advertises `capability`."
  @spec supports?(t(), capability(), String.t() | nil) :: boolean()
  def supports?(%__MODULE__{} = provider, capability, model \\ nil) do
    capability in capabilities(provider, model)
  end

  @doc "Cost of 1k input + 1k output tokens for `model`, or `nil` when unpriced."
  @spec cost_per_1k(t(), String.t() | nil) :: float() | nil
  def cost_per_1k(%__MODULE__{} = provider, model \\ nil) do
    case model_info(provider, model) do
      nil ->
        nil

      info ->
        with input when is_number(input) <- info.input_cost_per_1k,
             output when is_number(output) <- info.output_cost_per_1k do
          input + output
        else
          _ -> nil
        end
    end
  end

  @doc """
  Estimates the cost of a request from its character counts (~4 chars/token).

  Returns `nil` when the model has no pricing metadata.
  """
  @spec estimate_cost(t(), String.t() | nil, String.t() | nil, String.t() | nil) ::
          float() | nil
  def estimate_cost(%__MODULE__{} = provider, model, prompt, completion) do
    case model_info(provider, model) do
      nil ->
        nil

      info when is_number(info.input_cost_per_1k) and is_number(info.output_cost_per_1k) ->
        input_tokens = estimate_tokens(prompt)
        output_tokens = estimate_tokens(completion)

        info.input_cost_per_1k * input_tokens / 1000 +
          info.output_cost_per_1k * output_tokens / 1000

      _ ->
        nil
    end
  end

  @doc "Rough token estimate: ~4 characters per token."
  @spec estimate_tokens(String.t() | nil) :: non_neg_integer()
  def estimate_tokens(nil), do: 0

  def estimate_tokens(text) when is_binary(text) do
    div(String.length(text) + 3, 4)
  end

  @doc """
  Calls the provider module with `model` pinned in the options.

  Options may be a map or a keyword list; they are passed through to the
  provider's `c:Lux.LLM.call/3` implementation.
  """
  @spec call(t(), String.t(), term(), map() | keyword()) ::
          {:ok, Lux.LLM.Response.t()} | {:error, term()}
  def call(%__MODULE__{} = provider, prompt, tools, opts \\ %{}) do
    opts = opts |> normalize_opts() |> Map.put_new(:model, provider.default_model)
    provider.module.call(prompt, tools, opts)
  end

  @doc "Normalises keyword list options into a map."
  @spec normalize_opts(map() | keyword()) :: map()
  def normalize_opts(opts) when is_map(opts), do: opts
  def normalize_opts(opts) when is_list(opts), do: Map.new(opts)
end
