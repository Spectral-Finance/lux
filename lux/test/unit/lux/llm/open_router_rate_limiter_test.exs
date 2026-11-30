defmodule Lux.LLM.OpenRouter.RateLimiterTest do
  use ExUnit.Case, async: true
  alias Lux.LLM.OpenRouter.RateLimiter

  @moduletag :unit

  test "enforces a shared quota across concurrent callers" do
    limiter = start_supervised!({RateLimiter, limit: 3, interval: 60_000})

    results =
      1..20
      |> Task.async_stream(fn _ -> RateLimiter.acquire(limiter) end)
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.count(results, &(&1 == :ok)) == 3
    assert Enum.count(results, &match?({:error, {:rate_limited, ms}} when ms > 0, &1)) == 17
  end

  test "permits requests again after the fixed window resets" do
    limiter = start_supervised!({RateLimiter, limit: 1, interval: 100})
    assert :ok = RateLimiter.acquire(limiter)
    assert {:error, {:rate_limited, delay}} = RateLimiter.acquire(limiter)
    Process.sleep(delay + 10)
    assert :ok = RateLimiter.acquire(limiter)
  end

  test "does not bypass a configured limiter when it is unavailable" do
    assert {:error, :rate_limiter_unavailable} =
             RateLimiter.acquire(:missing_openrouter_test_limiter)
  end
end
