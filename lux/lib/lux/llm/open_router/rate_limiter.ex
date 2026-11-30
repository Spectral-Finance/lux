defmodule Lux.LLM.OpenRouter.RateLimiter do
  @moduledoc """
  An optional shared, fixed-window request quota for OpenRouter clients.

  Start under your application's supervisor with `limit: 20, interval: 60_000`
  and an optional `:name`, then pass the PID or name as `:rate_limiter` to the
  client. Every HTTP attempt, including retries, consumes one permit. Rejected
  attempts return `{:error, {:rate_limited, retry_after_ms}}` without sending HTTP.
  Use a separate process for each account or key whose local quota you control.
  """
  use GenServer

  defmodule Error do
    @moduledoc false
    defexception [:reason, message: "OpenRouter local request quota rejected the attempt"]
  end

  @doc "Starts a request quota with a positive `:limit` and `:interval` in milliseconds."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(options) do
    GenServer.start_link(__MODULE__, options, Keyword.take(options, [:name]))
  end

  @doc "Reserves one HTTP attempt, or returns the time until the local window resets."
  @spec acquire(GenServer.server()) ::
          :ok | {:error, {:rate_limited, pos_integer()} | :rate_limiter_unavailable}
  def acquire(server) do
    GenServer.call(server, :acquire)
  catch
    :exit, _ -> {:error, :rate_limiter_unavailable}
  end

  @impl true
  def init(options) do
    case {Keyword.get(options, :limit), Keyword.get(options, :interval)} do
      {limit, interval}
      when is_integer(limit) and limit > 0 and is_integer(interval) and interval > 0 ->
        {:ok, %{limit: limit, interval: interval, used: 0, started: now()}}

      _ ->
        {:stop, :invalid_rate_limit}
    end
  end

  @impl true
  def handle_call(:acquire, _from, state) do
    current = now()

    state =
      if current - state.started >= state.interval,
        do: %{state | used: 0, started: current},
        else: state

    if state.used < state.limit do
      {:reply, :ok, %{state | used: state.used + 1}}
    else
      {:reply, {:error, {:rate_limited, state.interval - (current - state.started)}}, state}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
