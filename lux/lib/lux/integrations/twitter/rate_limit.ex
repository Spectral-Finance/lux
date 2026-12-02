defmodule Lux.Integrations.Twitter.RateLimit do
  @moduledoc """
  Parses per-response Twitter quotas without a shared, cross-user token bucket.

  Keep quotas separately for each user and endpoint. Pass a previously returned
  quota as `:rate_limit` to the client to reject requests locally until reset.
  Mutations are never retried automatically: an ambiguous response must not
  publish a second tweet or upload a second segment.
  """

  @doc "Parses quota headers; missing or malformed values remain nil."
  @spec from_headers(map() | list(), integer()) :: map()
  def from_headers(headers, now \\ System.system_time(:second)) do
    headers = Map.new(headers, fn {key, value} -> {String.downcase(key), List.wrap(value)} end)
    reset = number(headers, "x-rate-limit-reset")
    retry_after = number(headers, "retry-after")
    remaining = number(headers, "x-rate-limit-remaining")
    reset_wait = if remaining == 0, do: max((reset || now) - now, 0) * 1_000, else: 0

    %{
      limit: number(headers, "x-rate-limit-limit"),
      remaining: remaining,
      reset: reset,
      retry_after_ms: max((retry_after || 0) * 1_000, reset_wait)
    }
  end

  @doc "Returns the remaining wait in milliseconds for an exhausted quota."
  @spec wait_ms(map() | nil, integer()) :: non_neg_integer()
  def wait_ms(quota, now \\ System.system_time(:second))

  def wait_ms(%{remaining: 0, reset: reset}, now) when is_integer(reset),
    do: max(reset - now, 0) * 1_000

  def wait_ms(_, _), do: 0

  defp number(headers, key) do
    case Map.get(headers, key, []) do
      [value | _] when is_binary(value) ->
        case Integer.parse(value) do
          {number, ""} when number >= 0 -> number
          _ -> nil
        end

      _ ->
        nil
    end
  end
end
