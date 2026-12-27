{%- if feature_cron or feature_bucket_notifications %}
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::Json;
use axum_cloudevents::CloudEvent;
use serde::{Deserialize, Serialize};
use tracing::{info, instrument};

{% if feature_cron %}
/// Event type emitted by Knative PingSource. It is fixed by Knative and is not
/// configurable, so scheduled dispatch keys off this constant alone.
const SCHEDULED_EVENT_TYPE: &str = "dev.knative.sources.ping";
{% endif %}

#[derive(Debug, Deserialize)]
pub struct Ping {
    pub message: String,
}

#[derive(Debug, Serialize)]
pub struct Pong {
    pub reply: String,
    pub event_id: String,
}

{% if feature_cron %}
#[derive(Debug, Serialize)]
pub struct ScheduledAck {
    pub received: bool,
    pub event_id: String,
}
{% endif %}

{% if feature_s3 and feature_bucket_notifications %}
#[derive(Debug, Serialize)]
pub struct BucketNotificationAck {
    pub received: bool,
    pub event_id: String,
    pub records: usize,
}

/// Map the S3 `eventName` from a Ceph RGW notification to the bounded event
/// set used by the `bucket_notifications_received_total` metric.
///
/// The event name is request-controlled, so only the known S3 operations map
/// to a label value; anything else becomes `unknown`.
fn bucket_event_type(record: &serde_json::Value) -> &'static str {
    match record.get("eventName").and_then(|value| value.as_str()) {
        Some("s3:ObjectCreated:Put") => "put",
        Some("s3:ObjectCreated:Post") => "post",
        Some("s3:ObjectCreated:Copy") => "copy",
        Some("s3:ObjectCreated:CompleteMultipartUpload") => "multipart",
        Some("s3:ObjectRemoved:Delete") => "delete",
        Some("s3:ObjectRemoved:DeleteMarkerCreated") => "delete-marker",
        _ => "unknown",
    }
}

/// Notification topics generated for this project. The metric label is
/// restricted to this list, so a caller cannot grow the Prometheus label space
/// by inventing topics in the CloudEvent source.
pub const BUCKET_NOTIFICATION_TOPICS: &[&str] = &[
{% for event in bucket_notification_events %}
{% assign event_name = event | strip %}
{% if bucket_notification_topic_prefix != "" %}
    "{{ bucket_notification_topic_prefix | append: "-" | append: event_name }}",
{% else %}
    "{{ project_name | replace: "_", "-" | append: "-app-data-" | append: event_name }}",
{% endif %}
{% endfor %}
];

/// Extract the Kafka topic from a Knative KafkaSource CloudEvent source.
///
/// Only the canonical
/// `/apis/<group>/<version>/namespaces/<ns>/kafkasources/<name>#<topic>` shape
/// with a topic generated for this project is accepted. The source is
/// request-controlled, so anything else becomes `unknown`.
fn bucket_notification_topic(source: &str) -> &'static str {
    let Some((path, topic)) = source.rsplit_once('#') else {
        return "unknown";
    };
    let canonical = path.starts_with("/apis/") && path.contains("/kafkasources/");
    if canonical {
        for expected in BUCKET_NOTIFICATION_TOPICS {
            if *expected == topic {
                return expected;
            }
        }
    }
    "unknown"
}
{% endif %}

#[instrument(
    name = "event.handle",
    skip(event),
    fields(
        event_id = %event.id(),
        event_type = %event.r#type(),
        source = %event.source()
    )
)]
pub async fn handle_event(event: CloudEvent<serde_json::Value>) -> Response {
{% if feature_cron %}
    if event.r#type() == SCHEDULED_EVENT_TYPE {
        return handle_scheduled_event(event).await;
    }
{% endif %}
{% if feature_s3 and feature_bucket_notifications %}
    // Ceph RGW publishes S3 notifications as a JSON document with a top-level
    // "Records" array. Detect the payload shape instead of relying on one
    // CloudEvent type: KafkaSource may use its default type or the record
    // header depending on the content mode.
    let record_count = event
        .data
        .get("Records")
        .and_then(|value| value.as_array())
        .map(|records| records.len());
    if let Some(record_count) = record_count {
        return handle_bucket_notification(event, record_count).await;
    }
{% endif %}

    let event_id = event.id().to_string();
    match serde_json::from_value::<Ping>(event.data) {
        Ok(ping) => Json(Pong {
            reply: format!("pong: {}", ping.message),
            event_id,
        })
        .into_response(),
        Err(_) => (StatusCode::BAD_REQUEST, "Invalid ping event payload").into_response(),
    }
}

{% if feature_cron %}
#[instrument(
    name = "event.scheduled",
    skip(event),
    fields(
        event_id = %event.id(),
        event_type = %event.r#type(),
        source = %event.source()
    )
)]
async fn handle_scheduled_event(event: CloudEvent<serde_json::Value>) -> Response {
    // The cron payload is committed configuration (not a secret). It is also
    // the contract the scheduled-work E2E uses to locate this run's sentinel.
    metrics::counter!("scheduled_events_received_total").increment(1);
    info!(
        event_id = %event.id(),
        event_type = %event.r#type(),
        source = %event.source(),
        payload = ?event.data,
        "Received scheduled CloudEvent"
    );

    Json(ScheduledAck {
        received: true,
        event_id: event.id().to_string(),
    })
    .into_response()
}
{% endif %}
{% if feature_s3 and feature_bucket_notifications %}
#[instrument(
    name = "event.bucket_notification",
    skip(event),
    fields(
        event_id = %event.id(),
        event_type = %event.r#type(),
        source = %event.source(),
        records = %records
    )
)]
async fn handle_bucket_notification(
    event: CloudEvent<serde_json::Value>,
    records: usize,
) -> Response {
    // The S3 event name distinguishes put/post/copy/delete, while the
    // CloudEvent source embeds the Kafka topic after `#`. Both labels are
    // bounded: unknown event names and non-KafkaSource sources map to
    // `unknown`, so callers cannot grow the Prometheus label space.
    let event_type = event
        .data
        .get("Records")
        .and_then(|value| value.as_array())
        .and_then(|values| values.first())
        .map(bucket_event_type)
        .unwrap_or("unknown");
    let topic = bucket_notification_topic(event.source());
    metrics::counter!(
        "bucket_notifications_received_total",
        "event_type" => event_type.to_string(),
        "topic" => topic.to_string()
    )
    .increment(1);
    info!(
        event_id = %event.id(),
        event_type = %event.r#type(),
        source = %event.source(),
        s3_event_type = %event_type,
        topic = %topic,
        records = records,
        "Received Ceph RGW bucket notification"
    );

    Json(BucketNotificationAck {
        received: true,
        event_id: event.id().to_string(),
        records,
    })
    .into_response()
}

#[cfg(test)]
mod bucket_notification_tests {
    use super::{
        BUCKET_NOTIFICATION_TOPICS, bucket_event_type, bucket_notification_topic,
    };
    use serde_json::json;

    #[test]
    fn maps_known_s3_events_and_bounds_unknown_names() {
        let record = |name: &str| json!({ "eventName": name });
        assert_eq!(bucket_event_type(&record("s3:ObjectCreated:Put")), "put");
        assert_eq!(bucket_event_type(&record("s3:ObjectCreated:Post")), "post");
        assert_eq!(bucket_event_type(&record("s3:ObjectCreated:Copy")), "copy");
        assert_eq!(
            bucket_event_type(&record("s3:ObjectCreated:CompleteMultipartUpload")),
            "multipart"
        );
        assert_eq!(bucket_event_type(&record("s3:ObjectRemoved:Delete")), "delete");
        assert_eq!(
            bucket_event_type(&record("s3:ObjectRemoved:DeleteMarkerCreated")),
            "delete-marker"
        );
        assert_eq!(bucket_event_type(&record("s3:ObjectCreated:*")), "unknown");
        assert_eq!(bucket_event_type(&record("caller:chosen")), "unknown");
        assert_eq!(bucket_event_type(&json!({})), "unknown");
    }

    #[test]
    fn accepts_only_generated_kafkasource_topics() {
        let Some(&topic) = BUCKET_NOTIFICATION_TOPICS.first() else {
            return;
        };
        let source =
            format!("/apis/v1/namespaces/default/kafkasources/s3-app-data-put#{topic}");
        assert_eq!(bucket_notification_topic(&source), topic);
        assert_eq!(
            bucket_notification_topic(
                "/apis/v1/namespaces/default/kafkasources/s#attacker-invented"
            ),
            "unknown"
        );
        assert_eq!(bucket_notification_topic("/s3"), "unknown");
        assert_eq!(bucket_notification_topic("attacker#topic"), "unknown");
        assert_eq!(
            bucket_notification_topic("/apis/v1/namespaces/default/kafkasources/s#"),
            "unknown"
        );
    }
}
{% endif %}
{%- else %}
use axum::Json;
use axum_cloudevents::CloudEvent;
use serde::{Deserialize, Serialize};
use tracing::instrument;

#[derive(Debug, Deserialize)]
pub struct Ping {
    pub message: String,
}

#[derive(Debug, Serialize)]
pub struct Pong {
    pub reply: String,
    pub event_id: String,
}

#[instrument(
    name = "event.handle",
    skip(event),
    fields(
        event_id = %event.id(),
        event_type = %event.r#type(),
        source = %event.source(),
        message = %event.data.message
    )
)]
pub async fn handle_event(event: CloudEvent<Ping>) -> Json<Pong> {
    Json(Pong {
        reply: format!("pong: {}", event.data.message),
        event_id: event.id().to_string(),
    })
}
{%- endif %}
