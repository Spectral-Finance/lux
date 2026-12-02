# Twitter API v2

`Lux.Integrations.Twitter` provides OAuth user authentication, tweet creation,
deletion and editing, quotes, threads, media uploads, profile lookup, and
follow/unfollow operations. It uses the existing Req dependency.

## OAuth and token storage

Register an X developer application with OAuth 2.0 enabled and the exact callback
URI. Your application and account must have access to the endpoints you use.
X may charge for access; the examples and tests below do not contact X.

```elixir
alias Lux.Integrations.Twitter.{OAuth, Token}

{:ok, session} = OAuth.authorization_url(client_id, "https://your-app.example/callback")
# Store session in your server-side, per-user, short-lived session store.
# Redirect the user to session.url. Do not expose session.code_verifier.

# On callback: load AND consume the stored session once, then exchange promptly.
{:ok, token} = OAuth.exchange_code(session, callback_code, callback_state,
  client_secret: client_secret)
# Public/native clients omit :client_secret entirely.

token =
  if Token.valid?(token) do
    token
  else
    {:ok, replacement} = OAuth.refresh(token, client_id, client_secret: client_secret)
    # Atomically persist the whole replacement, including the rotated refresh token.
    replacement
  end

{:ok, _} = OAuth.revoke(token, client_id, client_secret: client_secret)
# On success, delete the stored tokens.
```

The default scopes are `tweet.read tweet.write users.read media.write offline.access`.
Pass `scopes: [...]` to request fewer scopes, or add `follows.write` for follow
mutations. State and PKCE verifiers come from cryptographically secure randomness;
the callback state is compared before a token request. Confidential clients use
HTTP Basic and all token requests use form encoding.

`Token.valid?/3` uses a 30-second expiry margin. Refresh explicitly before API
calls; a failed refresh requires your application to reauthorize the user. Tokens
are redacted when inspected, but the application must provide encrypted durable
storage and coordinate concurrent refreshes. The integration does not persist
credentials, add a global token store, or silently refresh and replay mutations.

## Tweets, quotes and threads

```elixir
alias Lux.Integrations.Twitter
opts = [token: token.access_token]

{:ok, response} = Twitter.create_tweet(%{text: "Hello from Lux"}, opts)
id = response.body["data"]["id"]
{:ok, _} = Twitter.get_tweet(id, opts)
{:ok, _} = Twitter.quote_tweet(id, %{text: "A quote"}, opts)
{:ok, edited} = Twitter.edit_tweet(id, %{text: "An eligible revision"}, opts)
{:ok, _} = Twitter.delete_tweet(edited.body["data"]["id"], opts)

{:ok, responses} = Twitter.create_thread([
  %{text: "First post"},
  %{text: "Reply to the first"},
  %{text: "Reply to the second"}
], opts)
```

Payload maps support atom or string keys, including nested media, poll and reply
fields. Editing uses `POST /2/tweets` with `edit_options.previous_post_id`; it
requires an eligible account and a post inside X's edit window. The API creates
a new revision, rather than changing the original ID in place.

Thread failures return `{:error, {:thread_failed, details}}`. `details.completed`
retains the successfully published responses, `details.failed_index` is zero
based, and `details.error` describes the failure. An ambiguous timeout may mean
the failed post was published too. Inspect the account before retrying; neither
the client nor the thread helper retries or rolls back tweets.

## Images, GIFs and videos

```elixir
alias Lux.Integrations.Twitter.Media

{:ok, bytes} = File.read("image.png")
{:ok, upload} = Media.upload(bytes, "image/png", opts)
media_id = upload.body["data"]["id"]
{:ok, _} = Twitter.create_tweet(%{text: "With media", media: %{media_ids: [media_id]}}, opts)
```

Supported content types are JPEG, PNG, WebP, GIF and MP4. The upload helper uses
the v2 initialize/append/finalize endpoints for all formats, with base64 JSON
segments of at most 4 MiB. Category and byte count are sent at initialization.
It waits for `processing_info.state` to succeed, respecting `check_after_secs`.
`max_polls: 10` bounds polling; `chunk_size:` can lower the segment size. X's
account, category, size and format restrictions still apply.

Errors after initialization include `{:media_upload_failed, %{media_id: id,
error: reason}}`. A `:processing_pending` error is resumable with
`Media.status(id, opts)`; it does not indicate an unusable upload. Never attach
media whose state is `pending`, `in_progress`, or `failed`.

For streaming files, use `Media.initialize/4`, then `Media.append/4` with raw
chunks and zero-based segment indices, `Media.finalize/2`, and `Media.status/2`.
The convenience helper accepts a binary and therefore keeps the file in memory.
It does not use a legacy v1.1 upload endpoint or require OAuth 1.0a credentials.

## User profiles and interactions

```elixir
{:ok, me} = Twitter.me(opts)
{:ok, _} = Twitter.get_user(me.body["data"]["id"],
  opts ++ [params: [{"user.fields", "description,profile_image_url"}]])
{:ok, _} = Twitter.user_by_username("Spectral_Labs", opts)
# Requires follows.write; source_id must be the token owner's ID.
{:ok, _} = Twitter.follow(source_id, target_id, opts)
{:ok, _} = Twitter.unfollow(source_id, target_id, opts)
```

Profile management here means v2 identity/profile lookup and follow management.
The v2 endpoints do not provide the legacy profile-name/avatar update operations;
the client does not invent a v2 update route or silently switch authentication.

For a Lux prism, call these functions from `handler/2` and pass the user token
through trusted execution context rather than placing it in a public tool schema:

```elixir
defmodule MyApp.PublishTweetPrism do
  use Lux.Prism,
    name: "Publish Tweet",
    description: "Publishes a tweet for an authorized user",
    input_schema: %{type: :object, properties: %{text: %{type: :string}}, required: ["text"]}

  def handler(input, %{twitter_token: access_token}) do
    Lux.Integrations.Twitter.create_tweet(input, token: access_token)
  end
end
```

## Quotas and errors

All successful API calls return `{:ok, %{body: decoded_body, rate_limit: quota}}`.
Partial API errors remain in the body alongside any data. Errors use
`{:error, %Lux.Integrations.Twitter.Error{kind: kind, status: status, body: body,
rate_limit: quota}}`. Kinds include `:unauthorized`, `:forbidden`, `:not_found`,
`:rate_limited`, `:server_error`, `:api_error`, and `:transport`. Missing tokens
and malformed local OAuth/media inputs fail before transport. No request struct
or authorization header is retained in an error. Upstream error bodies can still
contain sensitive content; redact them before logging.

Quota maps expose `limit`, `remaining`, `reset` (Unix seconds), and
`retry_after_ms`. Values absent from headers remain nil. Keep them per user and
endpoint, since X applies different buckets. To prevent a request while a known
bucket is exhausted, pass `rate_limit: previous_response.rate_limit` alongside
the token. `RateLimit.wait_ms/2` computes the remaining exhausted-bucket wait.
The client returns rate-limit errors rather than sleeping or retrying mutations.
Both redirects and automatic Req retries are disabled.

## Validation and benchmarks

From `lux/`, on the repository's Elixir/OTP versions with dependencies installed:

```sh
mix test test/unit/lux/integrations/twitter_test.exs test/unit/lux/integrations/twitter --include unit
mix test.unit
mix coveralls.json test/unit/lux/integrations/twitter_test.exs test/unit/lux/integrations/twitter --include unit
mix run --no-start bench/twitter.exs
mix format --check-formatted lib/lux/integrations/twitter.ex 'lib/lux/integrations/twitter/*.ex' 'test/unit/lux/integrations/twitter/*.exs' test/unit/lux/integrations/twitter_test.exs bench/twitter.exs
```

Tests use Req.Test without X credentials, covering request methods, paths and
encoding; OAuth PKCE/state/refresh/revocation; quota/error handling; sequential
threads with partial failures; image/GIF/video chunking and processing states.
The benchmark reports mean, p50 and p95 for local OAuth session generation,
mocked HTTP tweet creation and quota parsing. It measures CPU/transport overhead,
not remote X throughput or latency. Live X account authorization, account
eligibility, and plan access are not exercised by these tests.

Primary API references: [OAuth PKCE](https://docs.x.com/fundamentals/authentication/oauth-2-0/authorization-code),
[create/edit posts](https://docs.x.com/x-api/posts/create-post),
[initialize media](https://docs.x.com/x-api/media/initialize-media-upload),
[append media](https://docs.x.com/x-api/media/append-media-upload),
[finalize media](https://docs.x.com/x-api/media/finalize-media-upload),
and [processing status](https://docs.x.com/x-api/media/get-media-upload-status).
