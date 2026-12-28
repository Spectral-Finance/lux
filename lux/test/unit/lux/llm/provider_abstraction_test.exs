defmodule Lux.LLM.ProviderAbstractionTest do
  use UnitAPICase, async: false

  alias Lux.LLM.{Cache, CostTracker, FallbackChain, ModelSelector, Registry}

  defmodule MockSuccessProvider do
    def call(_prompt, _tools, _opts) do
      {:ok, %Lux.LLM.Response{content: "Success response", tool_calls: [], finish_reason: "stop"}}
    end
  end

  defmodule MockFailingProvider do
    def call(_prompt, _tools, _opts) do
      {:error, "429 Too Many Requests: Rate limit exceeded"}
    end
  end

  setup do
    start_supervised!({Registry, name: :test_registry})
    start_supervised!({CostTracker, name: :test_tracker})
    start_supervised!({Cache, name: :test_cache})
    Cache.clear()
    CostTracker.reset(:test_tracker)
    :ok
  end

  describe "Registry & Discovery" do
    test "lists and filters providers by capability" do
      providers = Registry.list_all(:test_registry)
      assert length(providers) >= 4

      tool_providers = Registry.find_by_capability(:test_registry, :tool_calling)
      assert length(tool_providers) >= 4
    end

    test "marks provider unhealthy on consecutive failures" do
      Registry.mark_failure(:test_registry, :openai, :timeout)
      Registry.mark_failure(:test_registry, :openai, :timeout)
      Registry.mark_failure(:test_registry, :openai, :timeout)

      openai = Registry.lookup(:test_registry, :openai)
      refute openai.healthy
    end
  end

  describe "ModelSelector" do
    test "orders providers by cost-optimized strategy" do
      all = Registry.list_all(:test_registry)
      sorted = ModelSelector.select_chain(all, strategy: :cost_optimized)
      [cheapest | _] = sorted
      assert cheapest.name in [:mira, :together_ai]
    end

    test "orders providers by reasoning-optimized strategy" do
      all = Registry.list_all(:test_registry)
      sorted = ModelSelector.select_chain(all, strategy: :reasoning_optimized)
      [top | _] = sorted
      assert top.name == :anthropic
    end
  end

  describe "FallbackChain" do
    test "cascades gracefully when primary provider returns 429" do
      chain = [
        %{name: :fail, module: MockFailingProvider, default_model: "fail-1"},
        %{name: :success, module: MockSuccessProvider, default_model: "succ-1"}
      ]

      assert {:ok, resp} = FallbackChain.call(chain, "Hello", [], %{})
      assert resp.content == "Success response"
      assert resp.metadata.provider == :success
    end

    test "returns error when all providers fail" do
      chain = [
        %{name: :fail1, module: MockFailingProvider, default_model: "fail-1"},
        %{name: :fail2, module: MockFailingProvider, default_model: "fail-2"}
      ]

      assert {:error, {:all_providers_failed, errors}} = FallbackChain.call(chain, "Hello", [], %{})
      assert length(errors) == 2
    end
  end

  describe "CostTracker" do
    test "computes precise USD token consumption" do
      cost = CostTracker.calculate_cost(1_000_000, 500_000, 5.0, 15.0)
      assert cost == 12.50
    end

    test "aggregates usage telemetry correctly" do
      CostTracker.record_request(:test_tracker, :openai, "gpt-4o", 100, 50, 0.001, 120)
      summary = CostTracker.get_summary(:test_tracker)
      assert summary.requests == 1
      assert summary.total_tokens == 150
      assert summary.by_provider.openai.tokens == 150
    end
  end

  describe "Cache" do
    test "stores and retrieves deterministic cached response" do
      key = Cache.compute_key("Translate this", [], %{model: "gpt-4o"})
      assert Cache.get(key) == :miss

      Cache.put(key, %{content: "Traduzido"})
      assert {:ok, %{content: "Traduzido"}} = Cache.get(key)
    end
  end
end
