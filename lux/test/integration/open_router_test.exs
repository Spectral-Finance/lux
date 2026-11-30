defmodule Lux.Integration.LLM.OpenRouterTest do
  use ExUnit.Case, async: true

  alias Lux.LLM.OpenRouter
  alias Lux.LLM.OpenRouter.RateLimiter

  @moduletag :integration

  # Exercise the actual Req/Finch HTTP stack against a loopback server, never a
  # paid service. The server's response script is private to each test.
  defmodule Server do
    @behaviour Plug
    def init(options), do: options

    def call(conn, {owner, script}) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(owner, {:request, conn.method, conn.request_path, body, conn.req_headers})

      {status, headers, response} =
        Agent.get_and_update(script, fn [next | rest] -> {next, rest} end)

      conn =
        Enum.reduce(headers, conn, fn {name, value}, acc ->
          Plug.Conn.put_resp_header(acc, name, value)
        end)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, Jason.encode!(response))
    end
  end

  defp start_server(responses) do
    script = start_supervised!({Agent, fn -> responses end})

    server =
      start_supervised!({Bandit, plug: {Server, {self(), script}}, ip: {127, 0, 0, 1}, port: 0})

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)

    [
      base_url: "http://127.0.0.1:#{port}/api/v1",
      api_key: "local-test-key",
      model: "test/model",
      req_options: [retry_log_level: false]
    ]
  end

  defp completion do
    %{
      "id" => "loopback",
      "model" => "test/actual-model",
      "choices" => [%{"message" => %{"content" => ~s({"ok":true})}, "finish_reason" => "stop"}],
      "usage" => %{"prompt_tokens" => 12, "completion_tokens" => 3, "cost" => 0.000003}
    }
  end

  test "HTTP chat, catalog, quota and billing reporting work together" do
    options =
      start_server([
        {200, [], %{"data" => [%{"id" => "test/model", "pricing" => %{"prompt" => "0.000001"}}]}},
        {200, [], %{"data" => %{"usage" => 2, "limit" => 5, "limit_remaining" => 3}}},
        {200, [], completion()}
      ])

    assert {:ok, [%{"id" => "test/model"}]} = OpenRouter.models(options)
    assert {:ok, %{"limit_remaining" => 3}} = OpenRouter.key_info(options)
    assert {:ok, signal} = OpenRouter.call("answer", [], options)
    assert signal.payload.model == "test/actual-model"
    assert OpenRouter.cost_report([signal]).cost == 0.000003
    assert_receive {:request, "GET", "/api/v1/models", "", _}
    assert_receive {:request, "GET", "/api/v1/key", "", _}
    assert_receive {:request, "POST", "/api/v1/chat/completions", body, headers}
    assert {"authorization", "Bearer local-test-key"} in headers
    assert Jason.decode!(body)["model"] == "test/model"
  end

  test "429 honors Retry-After before retrying the same request" do
    options =
      start_server([
        {429, [{"retry-after", "1"}], %{"error" => %{"message" => "rate limited"}}},
        {200, [], completion()}
      ])

    started = System.monotonic_time(:millisecond)
    assert {:ok, _} = OpenRouter.call("answer", [], options)
    assert System.monotonic_time(:millisecond) - started >= 900
    assert_receive {:request, "POST", _, first_body, _}
    assert_receive {:request, "POST", _, second_body, _}
    assert first_body == second_body
    refute_receive {:request, _, _, _, _}
  end

  test "transient server failures retry to the configured limit" do
    options =
      start_server([
        {503, [{"retry-after", "0"}], %{"error" => %{"message" => "unavailable"}}},
        {503, [{"retry-after", "0"}], %{"error" => %{"message" => "unavailable"}}},
        {200, [], completion()}
      ])

    assert {:ok, _} = OpenRouter.call("answer", [], Keyword.put(options, :max_retries, 2))
    for _ <- 1..3, do: assert_receive({:request, "POST", _, _, _})
    refute_receive {:request, _, _, _, _}
  end

  test "exhausted retries preserve the final rate-limit error" do
    response = {429, [{"retry-after", "0"}], %{"error" => %{"message" => "quota reached"}}}
    options = start_server(List.duplicate(response, 3))

    assert {:error, {:api_error, 429, %{"message" => "quota reached"}}} =
             OpenRouter.call("answer", [], Keyword.put(options, :max_retries, 2))

    for _ <- 1..3, do: assert_receive({:request, "POST", _, _, _})
    refute_receive {:request, _, _, _, _}
  end

  test "client errors are not retried even with retries enabled" do
    options = start_server([{400, [], %{"error" => %{"message" => "bad model"}}}])
    assert {:error, {:api_error, 400, _}} = OpenRouter.call("answer", [], options)
    assert_receive {:request, "POST", _, _, _}
    refute_receive {:request, _, _, _, _}
  end

  test "a shared local limiter stops excess HTTP requests" do
    limiter = start_supervised!({RateLimiter, limit: 1, interval: 60_000})
    options = start_server([{200, [], completion()}]) |> Keyword.put(:rate_limiter, limiter)
    assert {:ok, _} = OpenRouter.call("first", [], options)
    assert {:error, {:rate_limited, delay}} = OpenRouter.call("second", [], options)
    assert delay > 0
    assert_receive {:request, "POST", _, _, _}
    refute_receive {:request, _, _, _, _}
  end

  test "retries consume permits and cannot bypass the local quota" do
    limiter = start_supervised!({RateLimiter, limit: 1, interval: 60_000})

    options =
      start_server([{503, [{"retry-after", "0"}], %{"error" => %{"message" => "busy"}}}])
      |> Keyword.put(:rate_limiter, limiter)

    assert {:error, {:rate_limited, _}} = OpenRouter.call("answer", [], options)
    assert_receive {:request, "POST", _, _, _}
    refute_receive {:request, _, _, _, _}
  end
end
