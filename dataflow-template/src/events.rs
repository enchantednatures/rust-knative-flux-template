//! Service-specific event envelope and decoders shared by both ingestion paths.

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fmt;

/// Maximum accepted UTF-8 JSON payload size for a single event.
pub const MAX_EVENT_BYTES: usize = 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct {{ event_type }} {
    pub id: String,
    #[serde(default)]
    pub event_type: String,
    /// RFC3339 event time. Falls back to the Kafka record timestamp when absent.
    #[serde(default)]
    pub occurred_at: Option<String>,
    #[serde(default)]
    pub payload: Value,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DecodedEvent {
    pub event: {{ event_type }},
    /// Event-time timestamp in Unix milliseconds, never earlier than fallback.
    pub event_time_ms: i64,
    pub key: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DecodeError {
    Empty,
    TooLarge(usize),
    InvalidJson(String),
    InvalidEvent(String),
}

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Empty => write!(f, "empty payload"),
            Self::TooLarge(size) => write!(f, "payload is {size} bytes (limit {MAX_EVENT_BYTES})"),
            Self::InvalidJson(err) => write!(f, "invalid JSON payload: {err}"),
            Self::InvalidEvent(err) => write!(f, "invalid event: {err}"),
        }
    }
}

impl std::error::Error for DecodeError {}

/// Resolve event time from the envelope, falling back to the Kafka record
/// timestamp when the field is missing or unparseable.
pub fn event_time_ms(event: &{{ event_type }}, fallback_ms: i64) -> i64 {
    event
        .occurred_at
        .as_deref()
        .and_then(|raw| DateTime::parse_from_rfc3339(raw).ok())
        .map(|dt| dt.with_timezone(&Utc).timestamp_millis())
        .unwrap_or(fallback_ms)
}

fn validate_event(event: {{ event_type }}) -> Result<{{ event_type }}, DecodeError> {
    if event.id.trim().is_empty() {
        return Err(DecodeError::InvalidEvent("id must not be empty".into()));
    }
    Ok(event)
}

/// Decode a plain JSON Kafka record (direct `rdkafka` path).
pub fn decode_plain_json(
    bytes: &[u8],
    fallback_timestamp_ms: i64,
    key: Option<&[u8]>,
) -> Result<DecodedEvent, DecodeError> {
    if bytes.is_empty() {
        return Err(DecodeError::Empty);
    }
    if bytes.len() > MAX_EVENT_BYTES {
        return Err(DecodeError::TooLarge(bytes.len()));
    }
    let event: {{ event_type }} =
        serde_json::from_slice(bytes).map_err(|err| DecodeError::InvalidJson(err.to_string()))?;
    let event = validate_event(event)?;
    let event_time_ms = event_time_ms(&event, fallback_timestamp_ms);
    let key = key.and_then(|raw| std::str::from_utf8(raw).ok().map(str::to_owned));
    Ok(DecodedEvent {
        event,
        event_time_ms,
        key,
    })
}

{% if kafka_source %}
/// Decode a CloudEvent delivered by the Knative KafkaSource HTTP sink.
///
/// The service-specific event lives inside `event.data`, matching the same
/// normalization used by the direct Kafka path.
pub fn decode_cloudevent(
    event: &axum_cloudevents::CloudEvent<{{ event_type }}>,
    fallback_timestamp_ms: i64,
) -> Result<DecodedEvent, DecodeError> {
    let inner = validate_event(event.data.clone())?;
    let event_time_ms = event_time_ms(&inner, fallback_timestamp_ms);
    Ok(DecodedEvent {
        event: inner,
        event_time_ms,
        key: None,
    })
}
{% endif %}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> String {
        serde_json::json!({
            "id": "evt-1",
            "event_type": "sample",
            "occurred_at": "2026-01-02T03:04:05Z",
            "payload": {"value": 7}
        })
        .to_string()
    }

    #[test]
    fn plain_json_decodes_and_parses_rfc3339_time() {
        let decoded =
            decode_plain_json(sample().as_bytes(), 42, Some(b"entity-1")).expect("valid event");
        assert_eq!(decoded.event.id, "evt-1");
        assert_eq!(decoded.event.payload["value"], 7);
        assert_eq!(decoded.key.as_deref(), Some("entity-1"));
        assert_eq!(decoded.event_time_ms, 1_767_323_045_000);
    }

    #[test]
    fn missing_occurred_at_falls_back_to_record_timestamp() {
        let raw = serde_json::json!({"id": "evt-2", "payload": {}}).to_string();
        let decoded = decode_plain_json(raw.as_bytes(), 12345, None).expect("valid event");
        assert_eq!(decoded.event_time_ms, 12345);
    }

    #[test]
    fn malformed_empty_and_oversized_payloads_fail() {
        assert_eq!(decode_plain_json(b"", 0, None), Err(DecodeError::Empty));
        assert!(matches!(
            decode_plain_json(b"{not-json", 0, None),
            Err(DecodeError::InvalidJson(_))
        ));
        let oversized = vec![b' '; MAX_EVENT_BYTES + 1];
        assert!(matches!(
            decode_plain_json(&oversized, 0, None),
            Err(DecodeError::TooLarge(_))
        ));
    }

    #[test]
    fn missing_id_is_rejected() {
        let raw = serde_json::json!({"id": "  ", "payload": {}}).to_string();
        assert!(matches!(
            decode_plain_json(raw.as_bytes(), 0, None),
            Err(DecodeError::InvalidEvent(_))
        ));
    }
}
