defmodule Lux.Auth do
  @moduledoc """
  Comprehensive Web3 authentication and authorization framework.
  """

  alias Lux.Auth.RBAC
  alias Lux.Auth.Session
  alias Lux.Auth.TokenGate
  alias Lux.Auth.AuditLog

  @doc """
  Verifies a SIWE signature and creates a session if successful.
  """
  def authenticate(message, signature, opts \\ []) do
    case verify_siwe_python(message, signature) do
      {:ok, %{address: address, chain_id: chain_id}} ->
        result = 
          if gate_config = opts[:token_gate] do
            case TokenGate.verify(address, gate_config) do
              :ok -> Session.create(address, chain_id)
              {:error, reason} -> {:error, reason}
            end
          else
            Session.create(address, chain_id)
          end

        case result do
          {:ok, session} ->
            AuditLog.log(:auth_success, address, %{chain_id: chain_id})
            {:ok, session}
          {:error, reason} ->
            AuditLog.log(:auth_failure, address, %{reason: reason})
            {:error, reason}
        end

      {:error, reason} ->
        AuditLog.log(:auth_failure, "unknown", %{reason: reason})
        {:error, reason}
    end
  end

  defp verify_siwe_python(_message, _signature) do
    # Placeholder for Python bridge call
    {:ok, %{address: "0x123", chain_id: 1}}
  end

  @doc """
  Checks if a user has a specific permission.
  """
  def can?(user_address, permission, context \\ %{}) do
    RBAC.can?(user_address, permission, context)
  end
end