defmodule Lux.Integrations.Twitter.Client do
  @moduledoc """
  Twitter API v2 HTTP transport using Req.

  Every API request requires an explicit user `:token`. `:plug` supports Req.Test
  or a local integration server. `:params`, `:json`, `:receive_timeout`, and
  `:rate_limit` are supported. Successful responses retain the decoded `:body`
  and `:rate_limit`; failures return `{:error, %Twitter.Error{}}`.

  Neither redirects nor retries are enabled, including OAuth token exchange.
  Credentials are never read from the environment or included in logs.
  """
  alias Lux.Integrations.Twitter.{Error, RateLimit}

  @endpoint "https://api.x.com"
  @type result :: {:ok, %{body: term(), rate_limit: map()}} | {:error, Error.t()}

  @doc "Makes an authenticated request to a relative `/2/` endpoint."
  @spec request(atom(), String.t(), keyword()) :: result()
  def request(method, path, opts \\ []) do
    case opts[:token] do
      token when is_binary(token) and byte_size(token) > 0 ->
        send_request(
          method,
          path,
          [auth: {:bearer, token}] ++ Keyword.take(opts, [:json, :params]),
          opts
        )

      _ ->
        {:error, %Error{kind: :missing_token}}
    end
  end

  @doc "Sends a form-encoded OAuth token or revocation request."
  @spec oauth(String.t(), keyword(), String.t(), keyword()) :: result()
  def oauth(action, form, client_id, opts \\ []) when action in ["token", "revoke"] do
    auth =
      case opts[:client_secret] do
        secret when is_binary(secret) and byte_size(secret) > 0 ->
          [auth: {:basic, URI.encode_www_form(client_id) <> ":" <> URI.encode_www_form(secret)}]

        _ ->
          []
      end

    send_request(:post, "/2/oauth2/" <> action, [form: form] ++ auth, opts)
  end

  defp send_request(method, path, payload, opts) do
    cond do
      not String.starts_with?(path, "/2/") ->
        {:error, %Error{kind: :invalid_path}}

      RateLimit.wait_ms(opts[:rate_limit]) > 0 ->
        {:error, %Error{kind: :rate_limited, rate_limit: opts[:rate_limit]}}

      true ->
        [method: method, url: @endpoint <> path, retry: false, redirect: false]
        |> Keyword.merge(Keyword.take(opts, [:plug, :receive_timeout]))
        |> Keyword.merge(payload)
        |> Req.request()
        |> normalize()
    end
  end

  defp normalize({:ok, response}) do
    quota = RateLimit.from_headers(response.headers)

    if response.status in 200..299 do
      {:ok, %{body: response.body, rate_limit: quota}}
    else
      {:error,
       %Error{
         kind: kind(response.status),
         status: response.status,
         body: response.body,
         rate_limit: quota
       }}
    end
  end

  defp normalize({:error, reason}) do
    reason =
      case reason do
        %{reason: reason} when is_atom(reason) -> reason
        _ -> :request_failed
      end

    {:error, %Error{kind: :transport, reason: reason}}
  end

  defp kind(401), do: :unauthorized
  defp kind(403), do: :forbidden
  defp kind(404), do: :not_found
  defp kind(429), do: :rate_limited
  defp kind(status) when status >= 500, do: :server_error
  defp kind(_), do: :api_error
end
