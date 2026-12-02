defmodule Lux.Integrations.Twitter.RateLimitTest do
  use ExUnit.Case, async: true
  @moduletag :unit
  alias Lux.Integrations.Twitter.RateLimit

  test "a bucket with remaining requests does not require waiting for reset" do
    quota =
      RateLimit.from_headers(
        %{"x-rate-limit-remaining" => ["9"], "x-rate-limit-reset" => ["120"]},
        100
      )

    assert quota.retry_after_ms == 0
    assert RateLimit.wait_ms(quota, 100) == 0
  end

  test "parses Req headers and computes the exhausted reset wait" do
    quota =
      RateLimit.from_headers(
        %{
          "x-rate-limit-limit" => ["10"],
          "x-rate-limit-remaining" => ["0"],
          "x-rate-limit-reset" => ["105"],
          "retry-after" => ["2"]
        },
        100
      )

    assert quota == %{limit: 10, remaining: 0, reset: 105, retry_after_ms: 5000}
    assert RateLimit.wait_ms(quota, 100) == 5000
    assert RateLimit.wait_ms(quota, 106) == 0
    assert RateLimit.wait_ms(%{quota | remaining: 1}, 100) == 0
    assert RateLimit.wait_ms(nil, 100) == 0
  end

  test "handles case-insensitive tuple headers and malformed or missing values" do
    quota = RateLimit.from_headers([{"X-Rate-Limit-Limit", "10"}, {"Retry-After", "3"}], 100)
    assert quota.limit == 10
    assert quota.retry_after_ms == 3000

    for value <- ["invalid", "-1", "100x", nil, 1] do
      quota = RateLimit.from_headers(%{"x-rate-limit-reset" => value}, 100)
      assert quota.reset == nil
      assert quota.retry_after_ms == 0
    end

    assert RateLimit.from_headers(%{}, 100) == %{
             limit: nil,
             remaining: nil,
             reset: nil,
             retry_after_ms: 0
           }
  end
end
