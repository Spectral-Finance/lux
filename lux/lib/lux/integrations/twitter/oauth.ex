defmodule Lux.Integrations.Twitter.OAuth do
  @moduledoc """
  OAuth 2.0 Authorization Code with PKCE (S256), refresh and revocation.

  Save each authorization session in server-side, per-user, short-lived storage.
  Consume it once on callback. `exchange_code/4` validates the returned state
  before sending anything to X. Never put the verifier in a client-side URL or
  logs. Public clients omit `:client_secret`; confidential clients supply it.
  """
  alias Lux.Integrations.Twitter.{Client, Error, Token}
  @scopes ~w(tweet.read tweet.write users.read media.write offline.access)

  @doc "Creates an authorization URL and a fresh state/verifier session."
  @spec authorization_url(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def authorization_url(client_id, redirect_uri, opts \\ []) do
    if nonempty?(client_id) and nonempty?(redirect_uri) do
      verifier = random()
      state = random()
      challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

      query =
        URI.encode_query(%{
          response_type: "code",
          client_id: client_id,
          redirect_uri: redirect_uri,
          scope: Enum.join(Keyword.get(opts, :scopes, @scopes), " "),
          state: state,
          code_challenge: challenge,
          code_challenge_method: "S256"
        })

      {:ok,
       %{
         url: "https://x.com/i/oauth2/authorize?" <> query,
         state: state,
         code_verifier: verifier,
         client_id: client_id,
         redirect_uri: redirect_uri
       }}
    else
      {:error, %Error{kind: :invalid_oauth_parameters}}
    end
  end

  @doc "Validates CSRF state and exchanges the code for a redacted Token."
  @spec exchange_code(map(), String.t(), String.t(), keyword()) ::
          {:ok, Token.t()} | {:error, Error.t()}
  def exchange_code(session, code, returned_state, opts \\ []) do
    with true <-
           nonempty?(code) and nonempty?(session[:client_id]) and
             nonempty?(session[:redirect_uri]) and nonempty?(session[:code_verifier]),
         true <-
           nonempty?(session[:state]) and nonempty?(returned_state) and
             Plug.Crypto.secure_compare(session.state, returned_state),
         {:ok, response} <-
           Client.oauth(
             "token",
             [
               grant_type: "authorization_code",
               code: code,
               client_id: session.client_id,
               redirect_uri: session.redirect_uri,
               code_verifier: session.code_verifier
             ],
             session.client_id,
             opts
           ) do
      token(response.body, nil)
    else
      false -> {:error, %Error{kind: :invalid_oauth_parameters}}
      error -> error
    end
  end

  @doc "Refreshes a token; persist the replacement atomically before further use."
  @spec refresh(Token.t(), String.t(), keyword()) :: {:ok, Token.t()} | {:error, Error.t()}
  def refresh(%Token{} = previous, client_id, opts \\ []) do
    if nonempty?(previous.refresh_token) and nonempty?(client_id) do
      with {:ok, response} <-
             Client.oauth(
               "token",
               [
                 grant_type: "refresh_token",
                 refresh_token: previous.refresh_token,
                 client_id: client_id
               ],
               client_id,
               opts
             ) do
        token(response.body, previous)
      end
    else
      {:error, %Error{kind: :missing_refresh_token}}
    end
  end

  @doc "Revokes an access token. Delete your stored tokens after a successful response."
  @spec revoke(Token.t(), String.t(), keyword()) :: Client.result()
  def revoke(%Token{} = token, client_id, opts \\ []) do
    if nonempty?(token.access_token) and nonempty?(client_id) do
      Client.oauth("revoke", [token: token.access_token, client_id: client_id], client_id, opts)
    else
      {:error, %Error{kind: :invalid_oauth_parameters}}
    end
  end

  defp token(
         %{"access_token" => access, "expires_in" => expires, "token_type" => type} = body,
         previous
       )
       when is_binary(access) and byte_size(access) > 0 and is_integer(expires) and expires > 0 and
              is_binary(type) do
    if String.downcase(type) == "bearer" do
      {:ok,
       %Token{
         access_token: access,
         refresh_token: body["refresh_token"] || (previous && previous.refresh_token),
         expires_at: System.system_time(:second) + expires,
         scope: body["scope"] || (previous && previous.scope),
         token_type: type
       }}
    else
      {:error, %Error{kind: :invalid_token_response}}
    end
  end

  defp token(_, _), do: {:error, %Error{kind: :invalid_token_response}}
  defp nonempty?(value), do: is_binary(value) and value != ""
  defp random, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
end
