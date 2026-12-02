defmodule Lux.Integrations.Twitter.Error do
  @moduledoc """
  A Twitter API failure, including status and quota information when available.

  No request, authorization header, or token is retained. `body` contains the
  upstream error response, which callers should treat as potentially sensitive.
  Transport failures expose only their reason, rather than a request struct.
  """
  @type t :: %__MODULE__{
          kind: atom(),
          status: integer() | nil,
          body: term(),
          rate_limit: map(),
          reason: term()
        }
  defstruct [:kind, :status, :body, :reason, rate_limit: %{}]
end
