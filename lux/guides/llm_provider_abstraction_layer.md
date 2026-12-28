# Universal LLM Provider Abstraction Layer

The Lux LLM Provider Abstraction Layer provides a unified interface to orchestrate multiple LLM providers (OpenAI, Anthropic, Together AI, Mira Network, and custom endpoints) with automatic failover, cost accounting, and response caching.

## Features

- **Standardized Provider Contract**: Unifies %Lux.LLM.Response{} and %Lux.Signal{} into a predictable payload with normalized usage metadata.
- **Provider Registry**: Dynamically registers, inspects, and monitors provider health and capabilities.
- **Intelligent Model Selector**: Optimizes provider ordering by `:cost_optimized`, `:latency_optimized`, `:reasoning_optimized`, or `:balanced`.
- **Smart Fallback Chain**: Automatically cascades along the provider chain on rate limits (429), timeouts, and 5xx outages without side-effect duplicates.
- **Cost Tracker & Telemetry**: Computes USD spend and aggregates token metrics per provider.
- **Deterministic Cache**: Eliminates redundant upstream queries via SHA-256 prompt-keyed ETS storage with TTL.
