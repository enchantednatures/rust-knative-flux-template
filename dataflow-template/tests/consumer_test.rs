use {{ crate_name }}::events::decode_plain_json;
use {{ crate_name }}::worker::transform_event;

#[test]
fn direct_consumer_decoder_matches_worker_input() {
    let raw = br#"{"id":"d-1","event_type":"direct","payload":{"v":2}}"#;
    let decoded = decode_plain_json(raw, 42, Some(b"k-1")).expect("decodes");
    let processed = transform_event(&decoded).expect("maps");
    assert_eq!(processed.id, "d-1");
    assert_eq!(processed.key.as_deref(), Some("k-1"));
    assert_eq!(processed.event_time_ms, 42);
}
