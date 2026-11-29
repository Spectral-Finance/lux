defmodule Lux.Auth.AuditLog do
  @moduledoc """
  Audit logging for authentication and authorization events.
  """
  require Logger

  def log(event, address, metadata \\ %{}) do
    log_entry = %{
      event: event,
      address: address,
      metadata: metadata,
      timestamp: DateTime.utc_now()
    }
    Logger.info("Audit Log: #{inspect(log_entry)}")
    {:ok, log_entry}
  end
end