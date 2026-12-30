defmodule Lux.LLM.FallbackTest do
  use ExUnit.Case, async: false

  alias Lux.LLM.Fallback
  alias Lux.LLM.Registry

  defmodule OK do
    @moduledoc false
    @behaviour Lux.LLM

    @impl true
    def call(prompt, _tools, opts) do
      send(self(), {:llm_called, opts})
      {:ok, %Lux.LLM.Response{content: "echo: #{prompt}"}}
    end
  end

  defmodule Down do
    @moduledoc false
    @behaviour Lux.LLM

    @impl true
    def call(_prompt, _tools, opts) do
      send(self(), {:llm_called, opts})
      {:error, "503 service unavailable"}
    end
  end

  defmodule Auth do
    @moduledoc false
    @behaviour Lux.LLM

    @impl true
    def call(_prompt, _tools, opts) do
      send(self(), {:llm_called, opts})
      {:error, "401 unauthorized: invalid api key"}
    end
  end

  defmodule Flaky do
    @moduledoc false
    @behaviour Lux.LLM

    @impl true
    def call(_prompt, _tools, opts) do
      send(self(), {:llm_called, opts})
      count = Process.get(:flaky_calls, 0) + 1
      Process.put(:flaky_calls, count)

      if count == 1 do
        {:error, "timeout waiting for response"}
      else
        {:ok, %Lux.LLM.Response{content: "recovered"}}
      end
    end
  end

  setup do
    Registry.reset()
    Process.delete(:flaky_calls)
    on_exit(&Registry.reset/0)

    Registry.register(%{
      name: :ok_p,
      module: OK,
      default_model: "ok-1",
      priority: 10,
      models: %{
        "ok-1" => %{
          tier: :default,
          input_cost_per_1k: 1.0,
          output_cost_per_1k: 2.0,
          capabilities: [:text, :tools]
        }
      }
    })

    Registry.register(%{
      name: :down_p,
      module: Down,
      default_model: "down-1",
      models: %{"down-1" => %{capabilities: [:text, :tools]}}
    })

    Registry.register(%{
      name: :auth_p,
      module: Auth,
      default_model: "auth-1",
      models: %{"auth-1" => %{capabilities: [:text, :tools]}}
    })

    Registry.register(%{
      name: :flaky_p,
      module: Flaky,
      default_model: "flaky-1",
      models: %{"flaky-1" => %{capabilities: [:text, :tools]}}
    })

    :ok
  end

  test "returns the first successful response with telemetry" do
    assert {:ok, response, stats} = Fallback.call("hi", [], chain: [:ok_p])

    assert response.content == "echo: hi"
    assert [%{provider: :ok_p, model: "ok-1", classification: :ok, error: nil}] = stats.attempts
    assert stats.providers_tried == 1
    assert stats.total_duration_ms >= 0
    assert_received {:llm_called, opts}
    assert opts.model == "ok-1"
  end

  test "falls through to the next provider on a retryable error" do
    assert {:ok, response, stats} = Fallback.call("hi", [], chain: [:down_p, :ok_p])

    assert response.content == "echo: hi"
    assert stats.providers_tried == 2

    assert [
             %{provider: :down_p, classification: :retryable, error: "503 service unavailable"},
             %{provider: :ok_p, classification: :ok}
           ] = stats.attempts

    assert_received {:llm_called, %{model: "down-1"}}
    assert_received {:llm_called, %{model: "ok-1"}}
  end

  test "permanent errors skip intra-provider retries but still fall back" do
    assert {:ok, _response, stats} =
             Fallback.call("hi", [], chain: [:auth_p, :ok_p], retries: 3)

    assert [%{provider: :auth_p, classification: :permanent}, %{provider: :ok_p}] = stats.attempts

    assert_received {:llm_called, %{model: "auth-1"}}
    refute_received {:llm_called, %{model: "auth-1"}}
  end

  test "retries retryable errors on the same provider" do
    assert {:ok, response, stats} = Fallback.call("hi", [], chain: [:flaky_p], retries: 2)

    assert response.content == "recovered"
    assert [%{model: "flaky-1"}, %{model: "flaky-1"}] = stats.attempts
    assert [%{classification: :retryable}, %{classification: :ok}] = stats.attempts
  end

  test "returns the last error when the whole chain fails" do
    assert {:error, "503 service unavailable", stats} =
             Fallback.call("hi", [], chain: [:down_p, :down_p], retries: 1)

    # two providers x (1 attempt + 1 retry) for the retryable error
    assert length(stats.attempts) == 4
    assert stats.providers_tried == 1
  end

  test "skips unknown providers and fails when none remain" do
    assert {:error, :no_providers_available, stats} = Fallback.call("hi", [], chain: [:ghost])
    assert stats.attempts == []

    assert {:ok, _response, _stats} = Fallback.call("hi", [], chain: [:ghost, :ok_p])
  end

  test "merges provider_opts into every call" do
    assert {:ok, _response, _stats} =
             Fallback.call("hi", [], chain: [:ok_p], provider_opts: %{temperature: 0.1})

    assert_received {:llm_called, opts}
    assert opts.temperature == 0.1
    assert opts.model == "ok-1"
  end

  test "estimates cost from pricing metadata" do
    assert {:ok, _response, stats} = Fallback.call(String.duplicate("a", 400), [], chain: [:ok_p])

    # ~4 chars/token: 400 char prompt -> 100 tokens, "echo: " + 400 chars -> 102 tokens
    assert_in_delta stats.estimated_cost, 1.0 * 100 / 1000 + 2.0 * 102 / 1000, 1.0e-9
    assert [%{cost: cost}] = stats.attempts
    assert cost > 0
  end

  test "estimated cost is nil when no pricing is configured" do
    assert {:error, _reason, stats} = Fallback.call("hi", [], chain: [:down_p])
    assert [%{cost: nil}] = stats.attempts
    assert is_nil(stats.estimated_cost)
  end

  test "builds the chain from select criteria" do
    assert {:ok, _response, stats} = Fallback.call("hi", [], select: %{provider: :ok_p})
    assert [%{provider: :ok_p}] = stats.attempts
  end

  test "classify/1 separates retryable from permanent errors" do
    assert Fallback.classify("rate limit exceeded, try again later") == :retryable
    assert Fallback.classify("gateway timeout") == :retryable
    assert Fallback.classify("connection closed") == :retryable
    assert Fallback.classify("401 unauthorized") == :permanent
    assert Fallback.classify("invalid api key") == :permanent
    assert Fallback.classify(%{unexpected: :shape}) == :retryable
  end
end
