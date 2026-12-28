mod common;

use axum::http::StatusCode;
use serde_json::json;

#[tokio::test]
async fn test_cloudevent_ping() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .content_type("application/json")
        .json(&json!({
            "specversion": "1.0",
            "id": "test-123",
            "type": "ping",
            "source": "/test",
            "data": {
                "message": "hello"
            }
        }))
        .await;

    response.assert_status_ok();
    response.assert_json(&json!({
        "reply": "pong: hello",
        "event_id": "test-123"
    }));
}

#[tokio::test]
async fn test_cloudevent_structured_body_with_ce_headers() {
    // Regression for the Knative Kafka broker dispatcher shape: a full
    // structured CloudEvent body delivered with `ce-*` headers. The extractor
    // must prefer the structured body instead of reading it as binary data.
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .add_header("ce-specversion", "1.0")
        .add_header("ce-id", "test-dispatcher")
        .add_header("ce-source", "/apis/v1/namespaces/default/kafkasources/test")
        .add_header("ce-type", "dev.knative.kafka.event")
        .content_type("application/json")
        .json(&json!({
            "specversion": "1.0",
            "id": "test-dispatcher",
            "type": "dev.knative.kafka.event",
            "source": "/apis/v1/namespaces/default/kafkasources/test",
            "data": {
                "message": "from dispatcher"
            }
        }))
        .await;

    response.assert_status_ok();
    response.assert_json(&json!({
        "reply": "pong: from dispatcher",
        "event_id": "test-dispatcher"
    }));
}

#[tokio::test]
async fn test_cloudevent_missing_id() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .content_type("application/json")
        .json(&json!({
            "specversion": "1.0",
            "type": "ping",
            "source": "/test",
            "data": {
                "message": "hello"
            }
        }))
        .await;

    response.assert_status(StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn test_cloudevent_invalid_json() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .content_type("application/json")
        .text("{ invalid json }")
        .await;

    response.assert_status(StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn test_cloudevent_with_custom_message() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .content_type("application/json")
        .json(&json!({
            "specversion": "1.0",
            "id": "test-456",
            "type": "ping",
            "source": "/test",
            "data": {
                "message": "testing 123"
            }
        }))
        .await;

    response.assert_status_ok();
    response.assert_json(&json!({
        "reply": "pong: testing 123",
        "event_id": "test-456"
    }));
}

{% if feature_s3 and feature_bucket_notifications %}
use {{ crate_name }}::handlers::events::BUCKET_NOTIFICATION_TOPICS;

#[tokio::test]
async fn test_bucket_notification_cloudevent() {
    {% if feature_redis %}
    if !common::redis_reachable().await {
        assert!(
            std::env::var("REQUIRE_REDIS").is_err(),
            "REQUIRE_REDIS is set but Redis is unreachable"
        );
        eprintln!("skipping test_bucket_notification_cloudevent: Redis is not reachable");
        return;
    }
    {% endif %}

    let state = common::create_test_state().await;
    let server = common::create_test_server(state.clone());
    let Some(&topic) = BUCKET_NOTIFICATION_TOPICS.first() else {
        eprintln!("skipping: no bucket notification topics configured");
        return;
    };
    let source =
        format!("/apis/v1/namespaces/default/kafkasources/s3-app-data-put-kafka-source#{topic}");

    let response = server
        .post("/")
        .content_type("application/json")
        .json(&json!({
            "specversion": "1.0",
            "id": "s3-123",
            "type": "com.amazonaws.s3.objectcreated",
            "source": source,
            "data": {
                "Records": [{
                    "eventName": "s3:ObjectCreated:Put",
                    "s3": {
                        "bucket": { "name": "bn-test-app-data" },
                        "object": { "key": "uploads/example.txt" }
                    }
                }]
            }
        }))
        .await;

    response.assert_status_ok();
    response.assert_json(&json!({
        "received": true,
        "event_id": "s3-123",
        "records": 1
    }));

    // A caller-controlled source and event name must not become label values.
    let response = server
        .post("/")
        .content_type("application/json")
        .json(&json!({
            "specversion": "1.0",
            "id": "s3-456",
            "type": "com.amazonaws.s3.objectcreated",
            "source": "/not-a-kafka-source#caller-topic",
            "data": {
                "Records": [{
                    "eventName": "caller:chosen",
                    "s3": {
                        "bucket": { "name": "bn-test-app-data" },
                        "object": { "key": "uploads/other.txt" }
                    }
                }]
            }
        }))
        .await;
    response.assert_status_ok();

    let rendered = state.metrics_handle.render();
    assert!(
        rendered.contains("event_type=\"put\""),
        "missing bounded put label: {rendered}"
    );
    assert!(
        rendered.contains(&format!("topic=\"{topic}\"")),
        "missing canonical topic label: {rendered}"
    );
    assert!(
        rendered.contains("event_type=\"unknown\""),
        "unknown event name was not bounded: {rendered}"
    );
    assert!(
        rendered.contains("topic=\"unknown\""),
        "non-KafkaSource topic was not bounded: {rendered}"
    );
    assert!(
        !rendered.contains("caller-topic") && !rendered.contains("caller:chosen"),
        "caller-controlled values leaked into metrics: {rendered}"
    );
}
{% endif %}

{% if feature_cron %}
#[tokio::test]
async fn test_scheduled_cloudevent() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .add_header("ce-specversion", "1.0")
        .add_header("ce-type", "dev.knative.sources.ping")
        .add_header("ce-source", "/apis/v1/namespaces/default/pingsources/test")
        .add_header("ce-id", "scheduled-123")
        .json(&json!({
            "message": "scheduled tick"
        }))
        .await;

    response.assert_status_ok();
    response.assert_json(&json!({
        "received": true,
        "event_id": "scheduled-123"
    }));
}

#[tokio::test]
async fn test_scheduled_missing_id() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let response = server
        .post("/")
        .add_header("ce-specversion", "1.0")
        .add_header("ce-type", "dev.knative.sources.ping")
        .add_header("ce-source", "/apis/v1/namespaces/default/pingsources/test")
        .json(&json!({
            "message": "scheduled tick"
        }))
        .await;

    response.assert_status(StatusCode::BAD_REQUEST);
}
{% endif %}
