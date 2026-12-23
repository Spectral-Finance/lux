use serde::{Deserialize, Serialize};

/// Helper trait for types that can be used as test fixtures
pub trait LuxFixture: Serialize + for<'de> Deserialize<'de> {
    fn load_from_lux(name: &str) -> Result<Self, crate::TestError> {
        crate::load_fixture(name)
    }
}

// Example implementation for a generic Agent state fixture
#[derive(Serialize, Deserialize, Debug)]
pub struct AgentStateFixture {
    pub agent_id: String,
    pub balance: u64,
    pub metadata: serde_json::Value,
}

impl LuxFixture for AgentStateFixture {}
