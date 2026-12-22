use {{ crate_name }}::events::{decode_plain_json, event_time_ms};

#[test]
fn plain_json_round_trip_and_timestamp_fallback() {
    let raw = br#"{"id":"evt-1","event_type":"sample","occurred_at":"2026-01-02T03:04:05Z","payload":{"x":1}}"#;
    let decoded = decode_plain_json(raw, 0, Some(b"key-1")).expect("decodes");
    assert_eq!(decoded.event.id, "evt-1");
    assert_eq!(decoded.key.as_deref(), Some("key-1"));
    assert_eq!(decoded.event_time_ms, 1_767_323_045_000);

    let fallback = decode_plain_json(br#"{"id":"evt-2","payload":{}}"#, 99, None)
        .expect("decodes fallback");
    assert_eq!(fallback.event_time_ms, 99);
    assert_eq!(event_time_ms(&fallback.event, 123), 123);
}
