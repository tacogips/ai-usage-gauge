use serde_json::Value;

pub fn render_value(value: &Value, json: bool) -> String {
    if json {
        return serde_json::to_string_pretty(value).unwrap_or_else(|_| "{}".into());
    }
    if let Some(obj) = value.as_object() {
        let mut lines = Vec::new();
        for (k, v) in obj {
            match v {
                Value::String(s) => lines.push(format!("{k}: {s}")),
                Value::Number(n) => lines.push(format!("{k}: {n}")),
                Value::Bool(b) => lines.push(format!("{k}: {b}")),
                Value::Null => lines.push(format!("{k}: null")),
                Value::Array(arr) => lines.push(format!("{k}: {} item(s)", arr.len())),
                Value::Object(_) => lines.push(format!(
                    "{k}: {}",
                    serde_json::to_string(v).unwrap_or_default()
                )),
            }
        }
        return lines.join("\n");
    }
    serde_json::to_string_pretty(value).unwrap_or_default()
}

pub fn render_rate_limits(
    response: &ai_usage_core::types::RateLimitsResponse,
    now: chrono::DateTime<chrono::Utc>,
) -> String {
    use ai_usage_core::rate_limits::formatting::{credit_summary, reset_text};
    use ai_usage_core::types::{RateLimitProvider, RateLimitStatus};

    let mut lines = vec![format!(
        "Rate limits ({}; scope: {})",
        response.generated_at, response.scope
    )];
    for provider in &response.providers {
        let name = match provider.provider {
            RateLimitProvider::Claude => "Claude Code",
            RateLimitProvider::Codex => "Codex",
            RateLimitProvider::Gemini => "Gemini",
            RateLimitProvider::Kiro => "Kiro",
            RateLimitProvider::Muse => "Muse",
        };
        let status = match provider.status {
            RateLimitStatus::Ok => "ok",
            RateLimitStatus::Stale => "stale",
            RateLimitStatus::Unauthorized => "unauthorized",
            RateLimitStatus::Unavailable => "unavailable",
        };
        let mut parts = vec![status.to_string()];
        if let Some(plan) = &provider.plan_type {
            parts.push(format!("[{plan}]"));
        }
        for (label, window) in [("5h", &provider.five_hour), ("weekly", &provider.weekly)] {
            if let Some(window) = window {
                parts.push(format!(
                    "{label}: {:.1}% used ({})",
                    window.used_percent,
                    reset_text(window.resets_at, now)
                ));
            }
        }
        if let Some(credits) = &provider.credits {
            let mut text = credit_summary(credits);
            if credits.resets_at.is_some() {
                text.push_str(&format!(" ({})", reset_text(credits.resets_at, now)));
            }
            parts.push(text);
        }
        if provider.status != RateLimitStatus::Ok
            && provider.five_hour.is_none()
            && provider.weekly.is_none()
            && provider.credits.is_none()
        {
            if let Some(message) = &provider.message {
                parts.push(message.clone());
            }
        }
        lines.push(format!("{name}: {}", parts.join(" | ")));
    }
    lines.join("\n")
}
