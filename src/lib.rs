//! ai-usage-gauge - AI usage dashboard, CLI, and macOS menu bar app
//!
//! This crate provides the core functionality for the ai-usage-gauge project.

/// A placeholder function that returns a greeting message.
///
/// # Examples
///
/// ```
/// use ai-usage-gauge::hello;
/// assert_eq!(hello(), "Hello from ai-usage-gauge!");
/// ```
pub fn hello() -> &'static str {
    "Hello from ai-usage-gauge!"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_hello() {
        assert_eq!(hello(), "Hello from ai-usage-gauge!");
    }
}
