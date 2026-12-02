defmodule Lux.Integrations.Twitter.Token do
  @moduledoc """
  OAuth tokens with an absolute expiry time and redacted Inspect output.

  The host application owns durable storage. Store the entire replacement token
  atomically after refresh: the server can rotate the refresh token. Encrypt it
  at rest using your application's secret store; this struct is not encryption.
  """
  @derive {Inspect, except: [:access_token, :refresh_token]}
  defstruct [:access_token, :refresh_token, :expires_at, :scope, :token_type]

  @type t :: %__MODULE__{
          access_token: String.t(),
          refresh_token: String.t() | nil,
          expires_at: integer(),
          scope: String.t() | nil,
          token_type: String.t()
        }

  @doc "Checks expiry with a 30-second safety margin by default."
  @spec valid?(t(), integer(), non_neg_integer()) :: boolean()
  def valid?(token, now \\ System.system_time(:second), margin \\ 30) do
    is_binary(token.access_token) and token.access_token != "" and
      is_integer(token.expires_at) and token.expires_at > now + margin
  end
end
