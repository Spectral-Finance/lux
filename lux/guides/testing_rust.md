# Testing Rust in Lux

Lux provides a unified testing experience where Rust code can be tested alongside Elixir code.

## Running Tests

### Unified Runner
To run all tests (Elixir and Rust):
```bash
mix test
```

### Rust-Specific Runner
To run only Rust tests:
```bash
mix lux.test.rust
```

### Coverage
To generate coverage reports for Rust (requires `cargo-tarpaulin`):
```bash
mix lux.test.rust --coverage
```

## Writing Rust Tests

Rust tests should be placed in the `rust/` or `native/` directories. Use the `lux-rust-testing` crate for utilities.

### Example Rust Test
```rust
#[cfg(test)]
mod tests {
    use lux_testing::{load_fixture, TestResult};

    #[test]
    fn test_agent_logic() {
        // Load a fixture exported from Elixir
        let data: serde_json::Value = load_fixture("agent_config").unwrap();
        
        assert!(data.get("id").is_some());
    }
}
```

## Cross-Language Fixtures

You can export data from Elixir to be used in Rust tests:

```elixir
# In an Elixir test or setup
Lux.Testing.RustBridge.export_fixture("agent_config", %{id: "agent_1", type: "trading"})
```

Then in Rust:
```rust
let config: MyConfig = load_fixture("agent_config")?;
```

## CI Integration

The `mix lux.test.rust` task returns a non-zero exit code on failure, making it compatible with GitHub Actions and other CI tools.
