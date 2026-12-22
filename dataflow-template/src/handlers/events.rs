//! Knative KafkaSource CloudEvents HTTP sink.
//!
//! The route accepts the CloudEvent envelope and normalizes `event.data` into
//! the same service event type used by the direct Kafka consumer. It only uses
//! non-blocking `try_send`; a full queue returns 503 with Retry-After.

use axum::{
    Json,
    extract::State,
    http::{HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use axum_cloudevents::CloudEvent;
use chrono::Utc;
use metrics::counter;
use serde_json::json;
use tracing::instrument;

use crate::events::{decode_cloudevent, {{ event_type }}};
use crate::state::AppState;
use crate::worker::EnqueueError;

#[instrument(
    name = "handler.events",
    skip(state, event),
    fields(event_id = %event.id(), event_type = %event.r#type(), source = %event.source())
)]
pub async fn handle_event(
    State(state): State<AppState>,
    event: CloudEvent<{{ event_type }}>,
) -> Response {
    let fallback_ms = Utc::now().timestamp_millis();
    let decoded = match decode_cloudevent(&event, fallback_ms) {
        Ok(decoded) => decoded,
        Err(err) => {
            counter!("dataflow_decode_errors_total").increment(1);
            tracing::warn!(error = %err, "Rejected invalid CloudEvent payload");
            return (
                StatusCode::BAD_REQUEST,
                Json(json!({"error": "invalid event"})),
            )
                .into_response();
        }
    };

    match state.worker.try_enqueue(decoded) {
        Ok(()) => (StatusCode::ACCEPTED, Json(json!({"accepted": true}))).into_response(),
        Err(EnqueueError::Full) => {
            let mut response = (
                StatusCode::SERVICE_UNAVAILABLE,
                Json(json!({"error": "ingress queue full"})),
            )
                .into_response();
            response
                .headers_mut()
                .insert(header::RETRY_AFTER, HeaderValue::from_static("1"));
            response
        }
        Err(EnqueueError::Closed) => (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({"error": "ingress queue closed"})),
        )
            .into_response(),
    }
}
