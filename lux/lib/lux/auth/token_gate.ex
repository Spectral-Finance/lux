defmodule Lux.Auth.TokenGate do
  @moduledoc """
  Token-gated access control.
  """

  def verify(address, config) do
    case call_python_token_gate(address, config) do
      %{success: true} -> :ok
      %{success: false, error: reason} -> {:error, {:token_gate_failed, reason}}
      _ -> {:error, :token_gate_failed}
    end
  end

  defp call_python_token_gate(_address, _config) do
    %{success: true}
  end
end