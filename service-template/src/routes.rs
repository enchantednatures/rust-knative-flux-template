use std::sync::Arc;

use axum::{Router, body::Body, http::Request, routing};
use tower_governor::GovernorLayer;
use tower_governor::governor::GovernorConfigBuilder;
use tower_http::trace::TraceLayer;
{%- if generation_profile != "minimal" %}
use utoipa::OpenApi;
use utoipa_swagger_ui::SwaggerUi;
{%- endif %}

{%- if generation_profile != "minimal" %}
use crate::handlers::api;
{%- endif %}
{%- if kafka_source %}
use crate::handlers::events;
{%- endif %}
use service_core::health;
use service_core::middleware::{
    metrics_middleware, request_id_middleware, security_headers_middleware,
};
use service_core::observability;
use service_core::state::AppState;

{%- if generation_profile != "minimal" %}
#[derive(OpenApi)]
#[openapi(
    paths(
        health::liveness,
        health::readiness,
        health::metrics,
        {%- if generation_profile != "minimal" %}
        api::hello,
        {%- endif %}
    ),
    components(
        schemas(
            health::HealthResponse,
            {%- if generation_profile != "minimal" %}
            api::HelloResponse,
            api::HelloQuery,
            service_core::error::ValidationErrorResponse,
            {%- endif %}
        )
    ),
    tags(
        (name = "Health", description = "Health check endpoints"),
        (name = "API", description = "Application endpoints"),
    ),
    info(
        title = "{{ service_slug }} API",
        version = env!("CARGO_PKG_VERSION"),
        description = "Thin service built on the shared service-core crate"
    )
)]
struct ApiDoc;
{%- endif %}

/// Build the HTTP router for this service.
pub fn create_router(state: AppState) -> Router {
    let governor_conf = Arc::new(
        GovernorConfigBuilder::default()
            .per_second(100)
            .burst_size(50)
            .finish()
            .expect("Failed to build rate limiter configuration"),
    );

    let api_routes = api_v1_routes().layer(GovernorLayer {
        config: governor_conf,
    });

    Router::new()
        {%- if kafka_source %}
        // CloudEvents sink consumed by the Knative KafkaSource.
        .route("/", routing::post(events::handle_event))
        {%- endif %}
        // Health endpoints (not versioned)
        .route("/health/live", routing::get(health::liveness))
        .route("/health/ready", routing::get(health::readiness))
        // Prometheus scraping endpoint
        .route("/metrics", routing::get(health::metrics))
        // Versioned API
        .nest("/api/v1", api_routes)
        {%- if generation_profile != "minimal" %}
        .merge(SwaggerUi::new("/swagger-ui").url("/api-docs/openapi.json", ApiDoc::openapi()))
        {%- endif %}
        // Innermost: metrics run inside the HTTP span.
        .layer(axum::middleware::from_fn(metrics_middleware))
        .layer(axum::middleware::from_fn(security_headers_middleware))
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(|request: &Request<Body>| observability::make_http_span(request))
                .on_response(observability::on_http_response),
        )
        // Outermost: generate/propagate x-request-id before the span is built.
        .layer(axum::middleware::from_fn(request_id_middleware))
        .with_state(state)
}

fn api_v1_routes() -> Router<AppState> {
    Router::new()
        {%- if generation_profile != "minimal" %}
        .route("/hello", routing::get(api::hello))
        {%- endif %}
}
