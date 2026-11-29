defmodule Lux.Auth.Session do
  @moduledoc """
  Session management and handling.
  """

  defstruct [:id, :address, :chain_id, :expires_at, :created_at]

  @session_expiry 24 * 60 * 60

  def create(address, chain_id) do
    session = %__MODULE__{
      id: generate_session_id(),
      address: address,
      chain_id: chain_id,
      created_at: DateTime.utc_now(),
      expires_at: DateTime.add(DateTime.utc_now(), @session_expiry, :second)
    }
    {:ok, session}
  end

  def verify(_session_id) do
    {:ok, %__MODULE__{
      id: "mock_id",
      address: "0x123",
      chain_id: 1,
      expires_at: DateTime.add(DateTime.utc_now(), 3600, :second)
    }}
  end

  defp generate_session_id do
    :crypto.strong_rand_bytes(32) |> Base.encode64()
  end
end