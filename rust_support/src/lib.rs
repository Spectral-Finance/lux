use serde::{Deserialize, Serialize};
use std::fs;
use std::path::Path;
use thiserror::Error;

#[derive(Error, Debug)]
pub enum TestError {
    #[error("Fixture not found: {0}")]
    FixtureNotFound(String),
    #[error("Serialization error: {0}")]
    SerializationError(#[from] serde_json::Error),
    #[error("IO error: {0}")]
    IoError(#[from] std::io::Error),
}

/// Utility to load fixtures exported from Elixir/Lux
pub fn load_fixture<'a, T>(name: &str) -> Result<T, TestError> 
where 
    T: Deserialize<'a> + Serialize,
{
    // Look for fixtures in the standard Lux location
    let path = Path::new("../lux/priv/test_fixtures").join(format!("{}.json", name));
    
    if !path.exists() {
        return Err(TestError::FixtureNotFound(path.to_string_lossy().into_owned()));
    }

    let content = fs::read_to_string(path)?;
    // Note: In a real scenario, we'd handle lifetimes better, 
    // but for test fixtures, owned data is usually preferred.
    let data: T = serde_json::from_str(&content)?;
    Ok(data)
}

/// Standardized response for cross-language test assertions
#[derive(Serialize, Deserialize, Debug, PartialEq)]
pub struct TestResult {
    pub success: bool,
    pub message: String,
    pub data: Option<serde_json::Value>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_result_serialization() {
        let result = TestResult {
            success: true,
            message: "Test passed".to_string(),
            data: None,
        };
        let serialized = serde_json::to_string(&result).unwrap();
        assert!(serialized.contains("success\":true"));
    }
}
