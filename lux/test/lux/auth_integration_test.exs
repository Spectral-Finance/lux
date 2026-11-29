defmodule Lux.AuthIntegrationTest do
  use ExUnit.Case
  alias Lux.Auth

  test "full authentication and authorization flow" do
    message = "localhost wants you to sign in..."
    signature = "0x..."
    {:ok, session} = Auth.authenticate(message, signature)
    assert Auth.can?(session.address, "read")
    opts = [token_gate: %{contract_address: "0x123", min_balance: 1}]
    assert {:ok, _session} = Auth.authenticate(message, signature, opts)
  end
end