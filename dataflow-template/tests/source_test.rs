use {{ crate_name }}::events::decode_cloudevent;
use axum_cloudevents::{CloudEvent, CloudEventMetadata};

#[test]
fn cloudevent_envelope_normalizes_to_event_type() {
    let event = CloudEvent::new(
        CloudEventMetadata::new("ce-1", "/test", "sample"),
        {{ crate_name }}::events::{{ event_type }} {
            id: "ce-1".into(),
            event_type: "sample".into(),
            occurred_at: Some("2026-01-02T03:04:05Z".into()),
            payload: serde_json::json!({"ok": true}),
        },
    );
    let decoded = decode_cloudevent(&event, 0).expect("decodes");
    assert_eq!(decoded.event.id, "ce-1");
    assert_eq!(decoded.event_time_ms, 1_767_323_045_000);
}
