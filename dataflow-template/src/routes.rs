//! HTTP routing and middleware.

use std::sync::Arc;

use axum::{Router, body::Body, http::Request, routing::get};
{% if kafka_source or lakehouse %}
use axum::routing::post;
{% endif %}
use tower_http::trace::TraceLayer;

use service_core::middleware::{
    metrics_middleware, request_id_middleware, security_headers_middleware,
};
use service_core::observability;

use crate::handlers::health;
use crate::state::AppState;

/// Build the service router.
pub fn create_router(state: AppState) -> Router {
    #[allow(unused_mut)]
    let mut router = Router::new()
        .route("/health/live", get(health::liveness))
        .route("/health/ready", get(health::readiness))
        .route("/metrics", get(health::metrics));
{% if kafka_source %}

    // Knative KafkaSource sinks target `/` by default; `/events` is the
    // explicit HTTP ingress path. Both normalize to the same event type.
    router = router
        .route("/events", post(crate::handlers::events::handle_event))
        .route("/", post(crate::handlers::events::handle_event));
{% endif %}
{% if lakehouse %}

    // Mounted only when the lakehouse query flag is enabled at runtime.
    if state
        .lakehouse
        .as_ref()
        .map(|lakehouse| lakehouse.query_enabled())
        .unwrap_or(false)
    {
        router = router.route("/query", post(crate::handlers::query::handle_query));
    }
{% endif %}
    router
        .layer(axum::middleware::from_fn(metrics_middleware))
        .layer(axum::middleware::from_fn(security_headers_middleware))
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(|request: &Request<Body>| observability::make_http_span(request))
                .on_response(observability::on_http_response),
        )
        .layer(axum::middleware::from_fn(request_id_middleware))
        .with_state(state)
}

#[allow(dead_code)]
fn _assert_send_sync<T: Send + Sync>() {}

#[allow(dead_code)]
fn _assert_router_state() {
    _assert_send_sync::<Arc<AppState>>();
}
