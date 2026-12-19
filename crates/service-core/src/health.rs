use axum::{
    Json,
    extract::State,
    http::{StatusCode, header},
    response::IntoResponse,
};
use serde::{Deserialize, Serialize};
use tracing::instrument;
{% if feature_redis %}
#[cfg(any(feature = "redis", feature = "postgres", feature = "kafka"))]
{% else %}
#[cfg(any(feature = "postgres", feature = "kafka"))]
{% endif %}
use tracing::Instrument;
{%- if generation_profile != "minimal" %}
use utoipa::ToSchema;
{%- endif %}

use crate::state::AppState;

#[derive(Clone, Serialize, Deserialize{% if generation_profile != "minimal" %}, ToSchema{% endif %})]
pub struct HealthResponse {
    pub status: String,
}

/// Liveness probe - is the process alive?
///
/// Returns 200 OK if the server can respond.
/// No dependency checks - just confirms the process is running.
///
/// Kubernetes will restart the pod if this fails.
{%- if generation_profile != "minimal" %}
#[utoipa::path(
    get,
    path = "/health/live",
    tag = "Health",
    responses(
        (status = 200, description = "Service is alive", body = HealthResponse)
    )
)]
{%- endif %}
#[instrument(name = "health.liveness", level = "debug")]
pub async fn liveness() -> Json<HealthResponse> {
    Json(HealthResponse {
        status: "alive".into(),
    })
}

/// Readiness probe - can the service handle traffic?
///
/// {% if feature_redis %}When the `redis` feature is enabled, checks Redis connectivity with PING
/// first. {% endif %}When the corresponding features are enabled it probes
/// PostgreSQL (`SELECT 1`) and Kafka broker connectivity.
/// If a configured dependency is unreachable, returns 503 Service
/// Unavailable. With none of these features enabled the probe returns 200 OK
/// without touching any external dependency.
///
/// Kubernetes will remove the pod from Service endpoints if this fails,
/// but will NOT restart the pod.
{%- if generation_profile != "minimal" %}
#[utoipa::path(
    get,
    path = "/health/ready",
    tag = "Health",
    responses(
        (status = 200, description = "Service is ready", body = HealthResponse),
        (status = 503, description = "Service unavailable", body = HealthResponse)
    )
)]
{%- endif %}
#[instrument(name = "health.readiness", level = "debug", skip(_state))]
pub async fn readiness(
    State(_state): State<AppState>,
) -> Result<Json<HealthResponse>, (StatusCode, Json<HealthResponse>)> {
    {% if feature_redis %}
    #[cfg(feature = "redis")]
    {
        // Clone the multiplexed connection (cheap operation)
        let mut conn = _state.redis.clone();

        let redis_span = tracing::debug_span!(
            "redis.ping",
            otel.kind = "client",
            db.system.name = "redis",
            db.operation.name = "PING"
        );
        if let Err(e) = redis::cmd("PING")
            .query_async::<_, String>(&mut conn)
            .instrument(redis_span)
            .await
        {
            tracing::error!(error = %e, "Redis health check failed");
            return Err((
                StatusCode::SERVICE_UNAVAILABLE,
                Json(HealthResponse {
                    status: format!("redis unavailable: {}", e),
                }),
            ));
        }
    }
    {% endif %}

    #[cfg(feature = "postgres")]
    {
        // A lazy pool may hide an unreachable database until first use; probe it
        // here, bounded to 2s so a hung database cannot stall the probe past the
        // kubelet's own timeout.
        if let Some(pool) = &_state.postgres {
            let ping = sqlx::query_scalar::<_, i32>("SELECT 1").fetch_one(pool.as_ref());
            let postgres_span = tracing::debug_span!(
                "postgres.ping",
                otel.kind = "client",
                db.system.name = "postgresql",
                db.operation.name = "SELECT"
            );
            match tokio::time::timeout(
                std::time::Duration::from_secs(2),
                ping.instrument(postgres_span),
            )
            .await
            {
                Ok(Ok(_)) => {}
                Ok(Err(e)) => {
                    tracing::error!(error = %e, "PostgreSQL health check failed");
                    return Err((
                        StatusCode::SERVICE_UNAVAILABLE,
                        Json(HealthResponse {
                            status: format!("postgres unavailable: {}", e),
                        }),
                    ));
                }
                Err(_) => {
                    tracing::error!("PostgreSQL health check timed out");
                    return Err((
                        StatusCode::SERVICE_UNAVAILABLE,
                        Json(HealthResponse {
                            status: "postgres unavailable: health check timed out".into(),
                        }),
                    ));
                }
            }
        }
    }

    #[cfg(feature = "kafka")]
    {
        // If Kafka publishing is enabled, also check broker connectivity
        let kafka_span = tracing::debug_span!(
            "kafka.metadata",
            otel.kind = "client",
            messaging.system = "kafka",
            messaging.operation.type = "metadata"
        );
        if let Some(publisher) = &_state.kafka_publisher
            && let Err(e) = publisher.health_check().instrument(kafka_span).await
        {
            tracing::error!(error = %e, "Kafka health check failed");
            return Err((
                StatusCode::SERVICE_UNAVAILABLE,
                Json(HealthResponse {
                    status: format!("kafka unavailable: {}", e),
                }),
            ));
        }
    }

    Ok(Json(HealthResponse {
        status: "ready".into(),
    }))
}

/// Prometheus metrics endpoint
///
/// Returns Prometheus metrics in text format for scraping.
/// Metrics include:
/// - HTTP request metrics (via tower-http)
/// - Custom application metrics
/// - Kafka publish counters/histograms when the `kafka` feature is enabled
{%- if generation_profile != "minimal" %}
#[utoipa::path(
    get,
    path = "/metrics",
    tag = "Health",
    responses(
        (status = 200, description = "Prometheus metrics", content_type = "text/plain; version=0.0.4")
    )
)]
{%- endif %}
pub async fn metrics(State(state): State<AppState>) -> impl IntoResponse {
    let metrics_text = state.metrics_handle.render();

    (
        StatusCode::OK,
        [(
            header::CONTENT_TYPE,
            "text/plain; version=0.0.4; charset=utf-8",
        )],
        metrics_text,
    )
}
