# Web3 Authentication and Authorization

Lux provides a comprehensive framework for Web3-based authentication and authorization.

## Features

- **Sign-in with Ethereum (EIP-4361)**: Secure wallet-based authentication.
- **Multi-signature Support**: Support for smart contract wallets via EIP-1271.
- **Role-Based Access Control (RBAC)**: Manage permissions for different user roles.
- **Token Gating**: Restrict access based on token or NFT ownership.
- **Session Management**: Secure session handling with expiry.
- **Audit Logging**: Track all authentication and authorization events.

## Authentication Flow

To authenticate a user, you need their SIWE message and signature.

```elixir
{:ok, session} = Lux.Auth.authenticate(message, signature)
```

### Token Gating

You can also enforce token gating during authentication:

```elixir
opts = [
  token_gate: %{
    rpc_url: "https://mainnet.infura.io/v3/YOUR_KEY",
    contract_address: "0x...",
    min_balance: 1,
    token_type: "ERC20"
  }
]

{:ok, session} = Lux.Auth.authenticate(message, signature, opts)
```

## Authorization (RBAC)

Check if a user has permission to perform an action:

```elixir
if Lux.Auth.can?(user_address, "write") do
  # Perform action
else
  # Access denied
end
```

## Multi-signature Wallets

Lux supports EIP-1271 for smart contract wallets like Gnosis Safe. The authentication flow remains the same, but the underlying verification uses the contract's `isValidSignature` method.

## Audit Logs

All auth events are logged and can be used for security auditing:

```elixir
# Logs are automatically generated during authentication
# You can also manually log events:
Lux.Auth.AuditLog.log(:custom_event, user_address, %{detail: "some info"})
```