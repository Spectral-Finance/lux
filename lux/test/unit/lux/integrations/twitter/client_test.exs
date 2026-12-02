defmodule Lux.Integrations.Twitter.ClientTest do
  use ExUnit.Case, async: true
  @moduletag :unit
  alias Lux.Integrations.Twitter.{Client, Error}

  defp options, do: [token: "unit-token", plug: {Req.Test, __MODULE__}]

  test "requires an explicit token without sending an HTTP request" do
    assert {:error, %Error{kind: :missing_token}} = Client.request(:get, "/2/users/me")
    assert {:error, %Error{kind: :missing_token}} = Client.request(:get, "/2/users/me", token: "")

    assert {:error, %Error{kind: :invalid_path}} =
             Client.request(:get, "https://example.invalid", options())
  end

  test "returns decoded data, preserves partial errors, and extracts quotas" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "api.x.com"
      assert conn.method == "GET"
      conn = Plug.Conn.fetch_query_params(conn)
      assert conn.query_params == %{"user.fields" => "description"}

      conn
      |> Plug.Conn.put_resp_header("x-rate-limit-limit", "10")
      |> Plug.Conn.put_resp_header("x-rate-limit-remaining", "9")
      |> Req.Test.json(%{data: %{id: "1"}, errors: [%{detail: "Partial response"}]})
    end)

    assert {:ok,
            %{
              body: %{"data" => %{"id" => "1"}, "errors" => [_]},
              rate_limit: %{limit: 10, remaining: 9}
            }} =
             Client.request(
               :get,
               "/2/users/me",
               options() ++ [params: [{"user.fields", "description"}]]
             )
  end

  for {status, kind} <- [
        {400, :api_error},
        {401, :unauthorized},
        {403, :forbidden},
        {404, :not_found},
        {429, :rate_limited},
        {500, :server_error}
      ] do
    test "normalizes HTTP #{status} without losing its error body or quota" do
      Req.Test.expect(__MODULE__, 1, fn conn ->
        conn
        |> Plug.Conn.put_resp_header("retry-after", "2")
        |> Plug.Conn.put_status(unquote(status))
        |> Req.Test.json(%{title: "Upstream error", detail: "Explanation"})
      end)

      assert {:error,
              %Error{
                kind: unquote(kind),
                status: unquote(status),
                body: %{"detail" => "Explanation"},
                rate_limit: %{retry_after_ms: 2_000}
              }} =
               Client.request(:post, "/2/tweets", options() ++ [json: %{text: "Test"}])

      Req.Test.verify!(__MODULE__)
    end
  end

  test "returns non-JSON API errors" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 502, "Temporary gateway failure"))

    assert {:error, %Error{kind: :server_error, body: "Temporary gateway failure"}} =
             Client.request(:get, "/2/users/me", options())
  end

  test "does not follow redirects with a user token" do
    Req.Test.expect(__MODULE__, 1, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "https://example.invalid/steal")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert {:error, %Error{status: 302}} = Client.request(:get, "/2/users/me", options())
    Req.Test.verify!(__MODULE__)
  end

  test "transport errors are returned without request credentials" do
    Req.Test.expect(__MODULE__, 1, &Req.Test.transport_error(&1, :timeout))

    assert {:error, %Error{kind: :transport, reason: :timeout} = error} =
             Client.request(:post, "/2/tweets", options() ++ [json: %{text: "Test"}])

    refute inspect(error) =~ "unit-token"
    Req.Test.verify!(__MODULE__)
  end

  test "an exhausted saved quota rejects the request before transport" do
    quota = %{remaining: 0, reset: System.system_time(:second) + 30}

    assert {:error, %Error{kind: :rate_limited, rate_limit: ^quota}} =
             Client.request(:get, "/2/users/me", options() ++ [rate_limit: quota])
  end

  test "handles empty successful responses" do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 204, ""))
    assert {:ok, %{body: ""}} = Client.request(:delete, "/2/tweets/1", options())
  end
end
