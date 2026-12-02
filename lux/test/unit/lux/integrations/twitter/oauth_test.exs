defmodule Lux.Integrations.Twitter.OAuthTest do
  use ExUnit.Case, async: true
  @moduletag :unit
  alias Lux.Integrations.Twitter.{OAuth, Token, Error}
  defp options, do: [plug: {Req.Test, __MODULE__}]

  defp session do
    {:ok, session} = OAuth.authorization_url("client", "https://example.test/callback?a=b")
    session
  end

  test "uses fresh, cryptographically random state and S256 PKCE" do
    first = session()
    second = session()
    refute first.state == second.state
    refute first.code_verifier == second.code_verifier
    assert byte_size(first.code_verifier) == 43
    uri = URI.parse(first.url)
    assert uri.scheme == "https" and uri.host == "x.com"
    params = URI.decode_query(uri.query)
    assert params["response_type"] == "code"
    assert params["client_id"] == "client"
    assert params["redirect_uri"] == first.redirect_uri
    assert params["state"] == first.state
    assert params["code_challenge_method"] == "S256"

    assert params["code_challenge"] ==
             Base.url_encode64(:crypto.hash(:sha256, first.code_verifier), padding: false)

    assert "media.write" in String.split(params["scope"])
    assert "offline.access" in String.split(params["scope"])
    refute first.url =~ first.code_verifier

    assert {:ok, %{url: url}} =
             OAuth.authorization_url("client", "https://example.test", scopes: ["tweet.read"])

    assert URI.decode_query(URI.parse(url).query)["scope"] == "tweet.read"
  end

  test "rejects missing client parameters, callback codes, and mismatched state without HTTP" do
    assert {:error, %Error{kind: :invalid_oauth_parameters}} = OAuth.authorization_url("", "uri")
    assert {:error, %Error{kind: :invalid_oauth_parameters}} = OAuth.authorization_url("id", nil)

    for state <- ["bad-state", "", nil] do
      assert {:error, %Error{kind: :invalid_oauth_parameters}} =
               OAuth.exchange_code(session(), "code", state, options())
    end

    assert {:error, %Error{}} = OAuth.exchange_code(%{}, "", "", options())
  end

  test "exchanges a public client code using form encoding and computes expiry" do
    session = session()
    before = System.system_time(:second)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "POST" and conn.request_path == "/2/oauth2/token"
      assert Plug.Conn.get_req_header(conn, "authorization") == []
      assert [content_type] = Plug.Conn.get_req_header(conn, "content-type")
      assert content_type =~ "application/x-www-form-urlencoded"
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert URI.decode_query(body) == %{
               "grant_type" => "authorization_code",
               "code" => "a+b c",
               "client_id" => "client",
               "code_verifier" => session.code_verifier,
               "redirect_uri" => session.redirect_uri
             }

      Req.Test.json(conn, %{
        access_token: "access-secret",
        refresh_token: "refresh-secret",
        expires_in: 7200,
        token_type: "bearer",
        scope: "tweet.read"
      })
    end)

    assert {:ok, %Token{access_token: "access-secret", refresh_token: "refresh-secret"} = token} =
             OAuth.exchange_code(session, "a+b c", session.state, options())

    assert token.expires_at in (before + 7200)..(System.system_time(:second) + 7200)
    assert Token.valid?(token)
    refute inspect(token) =~ "access-secret"
    refute inspect(token) =~ "refresh-secret"
    refute Token.valid?(token, token.expires_at - 30)
    refute Token.valid?(%Token{access_token: "", expires_at: token.expires_at})
  end

  test "refreshes confidential clients with HTTP Basic, preserving scope and rotating refresh tokens" do
    previous = %Token{refresh_token: "old-refresh", scope: "tweet.write"}

    Req.Test.stub(__MODULE__, fn conn ->
      ["Basic " <> encoded] = Plug.Conn.get_req_header(conn, "authorization")
      assert Base.decode64!(encoded) == "client:client-secret"
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert URI.decode_query(body) == %{
               "grant_type" => "refresh_token",
               "refresh_token" => "old-refresh",
               "client_id" => "client"
             }

      Req.Test.json(conn, %{
        access_token: "new-access",
        refresh_token: "new-refresh",
        expires_in: 60,
        token_type: "Bearer"
      })
    end)

    assert {:ok,
            %Token{access_token: "new-access", refresh_token: "new-refresh", scope: "tweet.write"}} =
             OAuth.refresh(previous, "client", options() ++ [client_secret: "client-secret"])

    assert {:error, %Error{kind: :missing_refresh_token}} = OAuth.refresh(%Token{}, "client")
  end

  test "preserves a refresh token if the server omits a replacement" do
    Req.Test.stub(
      __MODULE__,
      &Req.Test.json(&1, %{access_token: "new", expires_in: 60, token_type: "bearer"})
    )

    assert {:ok, %Token{refresh_token: "previous"}} =
             OAuth.refresh(%Token{refresh_token: "previous"}, "client", options())
  end

  test "rejects malformed OAuth responses and propagates OAuth errors" do
    session = session()

    for body <- [
          %{},
          %{access_token: "", expires_in: 10, token_type: "bearer"},
          %{access_token: "access", expires_in: -1, token_type: "bearer"},
          %{access_token: "access", expires_in: 10, token_type: "unknown"},
          %{access_token: "access", expires_in: 10, token_type: nil}
        ] do
      Req.Test.stub(__MODULE__, &Req.Test.json(&1, body))

      assert {:error, %Error{kind: :invalid_token_response}} =
               OAuth.exchange_code(session, "code", session.state, options())
    end

    Req.Test.stub(__MODULE__, fn conn ->
      conn |> Plug.Conn.put_status(400) |> Req.Test.json(%{error: "invalid_grant"})
    end)

    assert {:error, %Error{status: 400, body: %{"error" => "invalid_grant"}}} =
             OAuth.exchange_code(session, "expired", session.state, options())
  end

  test "revokes tokens through a form request" do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.request_path == "/2/oauth2/revoke"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert URI.decode_query(body) == %{"token" => "access", "client_id" => "client"}
      Req.Test.json(conn, %{revoked: true})
    end)

    assert {:ok, %{body: %{"revoked" => true}}} =
             OAuth.revoke(%Token{access_token: "access"}, "client", options())

    assert {:error, %Error{}} = OAuth.revoke(%Token{}, "client", options())
  end
end
