defmodule Lux.LLM.RegistryTest do
  use ExUnit.Case, async: false

  alias Lux.LLM.Provider
  alias Lux.LLM.Registry

  defmodule CheapProvider do
    @moduledoc false
    @behaviour Lux.LLM

    @impl true
    def call(_prompt, _tools, _opts), do: {:ok, %Lux.LLM.Response{content: "cheap"}}
  end

  defmodule PremiumProvider do
    @moduledoc false
    @behaviour Lux.LLM

    @impl true
    def call(_prompt, _tools, _opts), do: {:ok, %Lux.LLM.Response{content: "premium"}}
  end

  setup do
    Registry.reset()
    on_exit(&Registry.reset/0)
    :ok
  end

  defp register_priced_providers do
    Registry.register(%{
      name: :budget,
      module: CheapProvider,
      default_model: "budget-mini",
      priority: 10,
      models: %{
        "budget-mini" => %{
          tier: :cheap,
          input_cost_per_1k: 0.1,
          output_cost_per_1k: 0.2,
          capabilities: [:text, :tools]
        }
      }
    })

    Registry.register(%{
      name: :premium,
      module: PremiumProvider,
      default_model: "premium-max",
      priority: 10,
      models: %{
        "premium-max" => %{
          tier: :smart,
          input_cost_per_1k: 5.0,
          output_cost_per_1k: 15.0,
          capabilities: [:text, :tools, :vision]
        }
      }
    })
  end

  test "built-in providers come from application config" do
    names = Registry.list() |> Enum.map(& &1.name)

    assert :openai in names
    assert :anthropic in names
    assert :together in names
    assert :mira in names

    assert {:ok, openai} = Registry.fetch(:openai)
    assert openai.module == Lux.LLM.OpenAI
    assert Map.has_key?(openai.models, openai.default_model)
    assert :cheap in Enum.map(openai.models, fn {_m, info} -> info.tier end)
    assert :smart in Enum.map(openai.models, fn {_m, info} -> info.tier end)
  end

  test "fetch/1 returns an error for unknown providers" do
    assert {:error, :not_found} = Registry.fetch(:does_not_exist)
  end

  test "register/1, unregister/1 and reset/0 manage runtime providers" do
    assert :ok =
             Registry.register(%{
               name: :custom,
               module: CheapProvider,
               default_model: "custom-1",
               models: %{"custom-1" => %{}}
             })

    assert {:ok, %{module: CheapProvider}} = Registry.fetch(:custom)
    assert Enum.count(Registry.list(), &(&1.name == :custom)) == 1

    assert :ok = Registry.unregister(:custom)
    assert {:error, :not_found} = Registry.fetch(:custom)

    Registry.register(%{
      name: :custom,
      module: CheapProvider,
      default_model: "custom-1",
      models: %{"custom-1" => %{}}
    })

    assert :ok = Registry.reset()
    assert {:error, :not_found} = Registry.fetch(:custom)
  end

  test "register/1 replaces a built-in provider of the same name" do
    assert {:ok, builtin} = Registry.fetch(:openai)

    Registry.register(%{
      name: :openai,
      module: CheapProvider,
      default_model: "override-1",
      models: %{"override-1" => %{}}
    })

    assert {:ok, replacement} = Registry.fetch(:openai)
    assert replacement.module == CheapProvider
    refute replacement == builtin
  end

  test "select/1 honours prefer: :cheap and prefer: :smart" do
    register_priced_providers()

    assert {:ok, %{provider: %{name: :budget}, model: "budget-mini"}} =
             Registry.select(%{prefer: :cheap})

    assert {:ok, %{provider: %{name: :premium}, model: "premium-max"}} =
             Registry.select(%{prefer: :smart})
  end

  test "select/1 filters by capability" do
    register_priced_providers()

    assert {:ok, %{provider: %{name: :premium}}} =
             Registry.select(%{capability: :vision, prefer: :smart})

    assert {:error, :not_found} = Registry.select(%{provider: :budget, capability: :vision})
    assert {:error, {:unsupported_capability, :audio}} = Registry.select(%{capability: :audio})
  end

  test "select/1 filters by provider, model and budget" do
    register_priced_providers()

    assert {:ok, %{provider: %{name: :premium}}} = Registry.select(%{provider: :premium})
    assert {:ok, %{model: "budget-mini"}} = Registry.select(%{model: "budget-mini"})
    assert {:error, :not_found} = Registry.select(%{provider: :missing})

    assert {:ok, %{provider: %{name: :budget}}} =
             Registry.select(%{max_cost_per_1k: 1.0, prefer: :cheap})

    assert {:error, :not_found} = Registry.select(%{max_cost_per_1k: 0.01})
  end

  test "select!/1 raises when nothing matches" do
    assert_raise ArgumentError, fn -> Registry.select!(%{capability: :audio}) end
  end

  test "chain/1 returns candidates best match first" do
    register_priced_providers()

    chain = Registry.chain(%{prefer: :cheap})

    assert hd(chain).provider.name == :budget
    assert Enum.any?(chain, &(&1.provider.name == :premium))
    assert Enum.all?(chain, &match?(%Provider{}, &1.provider))
  end

  test "provider metadata helpers expose capabilities and cost" do
    register_priced_providers()
    {:ok, provider} = Registry.fetch(:premium)

    assert Provider.supports?(provider, :vision, "premium-max")
    assert Provider.cost_per_1k(provider, "premium-max") == 20.0
    assert Provider.cost_per_1k(provider, "unknown-model") == nil

    # ~4 chars per token: 400 chars prompt -> 100 tokens, 200 chars reply -> 50 tokens
    cost =
      Provider.estimate_cost(
        provider,
        "premium-max",
        String.duplicate("a", 400),
        String.duplicate("b", 200)
      )

    assert_in_delta cost, 5.0 * 100 / 1000 + 15.0 * 50 / 1000, 1.0e-9
  end
end
