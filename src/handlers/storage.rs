{% if feature_s3 -%}
//! S3 storage example endpoint
//!
//! Demonstrates OpenDAL usage for S3 operations

use axum::{Json, extract::State, http::StatusCode};
use serde::{Deserialize, Serialize};
use tracing::{Instrument, instrument};
{%- if generation_profile != "minimal" %}
use utoipa::ToSchema;
{%- endif %}

use crate::{error::AppError, state::AppState};
{%- if feature_kafka %}
use std::sync::Arc;
{%- endif %}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq{% if generation_profile != "minimal" %}, ToSchema{% endif %})]
pub struct StorageTestData {
    pub message: String,
    pub timestamp: String,
    pub test_id: String,
}

#[derive(Serialize{% if generation_profile != "minimal" %}, ToSchema{% endif %})]
pub struct StorageExampleResponse {
    pub success: bool,
    pub write_key: String,
    pub write_size: usize,
    pub read_verified: bool,
    pub data: StorageTestData,
}

/// Example S3 storage operation
///
/// Demonstrates a complete write/read cycle:
/// 1. Generates test data
/// 2. Writes JSON to S3
/// 3. Reads it back
/// 4. Verifies integrity
/// 5. Cleans up test file
{%- if generation_profile != "minimal" %}
#[utoipa::path(
    post,
    path = "/api/v1/storage/example",
    tag = "Storage",
    responses(
        (status = 200, description = "Storage operation successful", body = StorageExampleResponse),
        (status = 500, description = "Storage operation failed")
    )
)]
{%- endif %}
#[instrument(
    name = "handler.storage_example",
    skip(state),
    fields(s3_key = tracing::field::Empty, s3_bytes = tracing::field::Empty),
    err
)]
pub async fn storage_example(
    State(state): State<AppState>,
) -> Result<(StatusCode, Json<StorageExampleResponse>), AppError> {
    // Generate test data
    let test_data = StorageTestData {
        message: "Hello from S3 storage!".to_string(),
        timestamp: chrono::Utc::now().to_rfc3339(),
        test_id: uuid::Uuid::new_v4().to_string(),
    };

    let key = format!("test/{}.json", test_data.test_id);
    let json_bytes = serde_json::to_vec(&test_data)
        .map_err(|e| AppError::Internal(format!("Serialization failed: {}", e)))?;
    let write_size = json_bytes.len();

    tracing::Span::current().record("s3_key", key.as_str());
    tracing::Span::current().record("s3_bytes", write_size);

    // Write to S3
    let write_span = tracing::info_span!(
        "s3.put_object",
        otel.kind = "client",
        s3.key = %key,
        s3.object.size = write_size
    );
    state
        .storage
        .write(&key, json_bytes)
        .instrument(write_span)
        .await
        .map_err(|e| AppError::Internal(format!("S3 write failed: {}", e)))?;

    // Read back from S3
    let read_span = tracing::info_span!("s3.get_object", otel.kind = "client", s3.key = %key);
    let retrieved = state
        .storage
        .read(&key)
        .instrument(read_span)
        .await
        .map_err(|e| AppError::Internal(format!("S3 read failed: {}", e)))?;

    let retrieved_data: StorageTestData = serde_json::from_slice(&retrieved.to_vec())
        .map_err(|e| AppError::Internal(format!("Deserialization failed: {}", e)))?;

    // Verify data integrity
    let verified = retrieved_data == test_data;

    tracing::debug!(
        key = %key,
        verified = verified,
        "Read test data from S3"
    );

    // Cleanup: delete test file
    let delete_span = tracing::info_span!("s3.delete_object", otel.kind = "client", s3.key = %key);
    state
        .storage
        .delete(&key)
        .instrument(delete_span)
        .await
        .map_err(|e| AppError::Internal(format!("S3 delete failed: {}", e)))?;

    tracing::debug!(key = %key, "Cleaned up test file");

    {%- if feature_kafka %}
    // Publish event to Kafka asynchronously (non-blocking)
    if let Some(publisher) = &state.kafka_publisher {
        let publisher = Arc::clone(publisher);
        let broker_url = publisher.config.broker_url.clone();
        let topic = publisher.config.topic.clone();

        let mut event = crate::handlers::kafka::create_dummy_event(
            &publisher.config,
            "/api/v1/storage/example",
        );
        let event_id = event.id().to_string();

        // Keep the publish inside the request trace even though it runs after
        // the response has been produced.
        let publish_span = tracing::info_span!(
            "kafka.publish_task",
            otel.kind = "producer",
            messaging.system = "kafka",
            messaging.destination.name = %topic,
            messaging.operation.type = "publish",
            event_id = %event_id,
        );

        tokio::spawn(
            async move {
                event.traceparent = crate::observability::current_traceparent();

                match publisher.publish(&event).await {
                    Ok((partition, offset)) => {
                        tracing::debug!(
                            event_id = %event_id,
                            partition = partition,
                            offset = offset,
                            "Storage operation event published to Kafka"
                        );
                    }
                    Err(e) => {
                        let (error_type, error_context) = e.context();
                        tracing::error!(
                            error = %e,
                            error_type = %error_type,
                            error_context = %error_context,
                            event_id = %event_id,
                            broker = %broker_url,
                            topic = %topic,
                            "Failed to publish storage operation event to Kafka"
                        );
                    }
                }
            }
            .instrument(publish_span),
        );
    }
    {%- endif %}

    Ok((
        StatusCode::OK,
        Json(StorageExampleResponse {
            success: true,
            write_key: key,
            write_size,
            read_verified: verified,
            data: retrieved_data,
        }),
    ))
}
{%- endif %}
