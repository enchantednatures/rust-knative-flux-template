//! Regression tests for the request span hierarchy.
//!
//! These assert the contract the tracing layer is supposed to provide:
//! every handler span is a child of `http.request`, request IDs land on that
//! span, and Prometheus scrapes do not create request traces.

mod common;

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};

use axum::body::Body;
use axum::extract::ConnectInfo;
use axum::http::Request;
use axum::middleware::Next;
use axum::response::Response;
use tower::ServiceExt;
use tracing::{Id, Subscriber};
use tracing_subscriber::Layer;
use tracing_subscriber::filter::LevelFilter;
use tracing_subscriber::layer::{Context, SubscriberExt};
use tracing_subscriber::registry::LookupSpan;

use {{ crate_name }}::routes::create_router;

#[derive(Debug, Clone)]
struct CapturedSpan {
    id: Id,
    name: &'static str,
    parent: Option<Id>,
    fields: HashMap<String, String>,
}

#[derive(Debug, Clone, Default)]
struct SpanCapture {
    spans: Arc<Mutex<Vec<CapturedSpan>>>,
}

#[derive(Default)]
struct FieldVisitor {
    fields: HashMap<String, String>,
}

impl tracing::field::Visit for FieldVisitor {
    fn record_str(&mut self, field: &tracing::field::Field, value: &str) {
        self.fields
            .insert(field.name().to_string(), value.to_string());
    }

    fn record_debug(&mut self, field: &tracing::field::Field, value: &dyn std::fmt::Debug) {
        self.fields
            .insert(field.name().to_string(), format!("{value:?}"));
    }
}

impl<S> Layer<S> for SpanCapture
where
    S: Subscriber + for<'a> LookupSpan<'a>,
{
    fn on_new_span(&self, attrs: &tracing::span::Attributes<'_>, id: &Id, ctx: Context<'_, S>) {
        let parent = ctx.span(id).and_then(|span| span.parent()).map(|span| span.id());
        let mut visitor = FieldVisitor::default();
        attrs.record(&mut visitor);

        self.spans.lock().expect("capture lock").push(CapturedSpan {
            id: id.clone(),
            name: attrs.metadata().name(),
            parent,
            fields: visitor.fields,
        });
    }

    fn on_record(&self, id: &Id, values: &tracing::span::Record<'_>, _ctx: Context<'_, S>) {
        let mut visitor = FieldVisitor::default();
        values.record(&mut visitor);

        if let Some(span) = self
            .spans
            .lock()
            .expect("capture lock")
            .iter_mut()
            .find(|span| span.id == *id)
        {
            span.fields.extend(visitor.fields);
        }
    }
}

async fn inject_connect_info(mut request: Request<Body>, next: Next) -> Response {
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([127, 0, 0, 1], 0))));
    next.run(request).await
}

fn request(uri: &str) -> Request<Body> {
    Request::builder()
        .uri(uri)
        .body(Body::empty())
        .expect("request")
}

#[tokio::test]
async fn handler_spans_are_children_of_the_http_span() {
    let state = common::create_test_state().await;
    let app = create_router(state).layer(axum::middleware::from_fn(inject_connect_info));

    let capture = SpanCapture::default();
    let subscriber = tracing_subscriber::registry()
        .with(LevelFilter::TRACE)
        .with(capture.clone());
    let _guard = tracing::subscriber::set_default(subscriber);

    let response = app
        .clone()
        .oneshot(request("/health/live"))
        .await
        .expect("liveness response");
    assert_eq!(response.status(), 200);

{%- if generation_profile != "minimal" %}

    let response = app
        .clone()
        .oneshot(request("/api/v1/hello"))
        .await
        .expect("hello response");
    assert_eq!(response.status(), 200);
{%- endif %}

    // Prometheus scrapes must not create `http.request` spans.
    let response = app
        .clone()
        .oneshot(request("/metrics"))
        .await
        .expect("metrics response");
    assert_eq!(response.status(), 200);

    let spans = capture.spans.lock().expect("capture lock");

    let http_spans: Vec<_> = spans
        .iter()
        .filter(|span| span.name == "http.request")
        .collect();
    assert_eq!(
        http_spans.len(),
        {% if generation_profile == "minimal" %}1{% else %}2{% endif %},
        "{% if generation_profile == "minimal" %}expected one span for /health/live, got {http_spans:#?}{% else %}expected one span each for /health/live and /api/v1/hello, got {http_spans:#?}{% endif %}"
    );

{%- if generation_profile == "minimal" %}
    let handler = spans
        .iter()
        .find(|span| span.name == "health.liveness")
        .expect("missing health.liveness span");
    let parent = spans
        .iter()
        .find(|span| Some(&span.id) == handler.parent.as_ref())
        .expect("health.liveness has no captured parent");

    assert_eq!(
        parent.name, "http.request",
        "health.liveness should be a child of http.request"
    );
{%- else %}

    for handler_name in ["health.liveness", "handler.hello"] {
        let handler = spans
            .iter()
            .find(|span| span.name == handler_name)
            .unwrap_or_else(|| panic!("missing {handler_name} span"));
        let parent = spans
            .iter()
            .find(|span| Some(&span.id) == handler.parent.as_ref())
            .unwrap_or_else(|| panic!("{handler_name} has no captured parent"));

        assert_eq!(
            parent.name, "http.request",
            "{handler_name} should be a child of http.request"
        );
    }
{%- endif %}
}

#[tokio::test]
async fn readiness_dependency_checks_are_nested() {
    let state = common::create_test_state().await;
    let app = create_router(state);

    let capture = SpanCapture::default();
    let subscriber = tracing_subscriber::registry()
        .with(LevelFilter::TRACE)
        .with(capture.clone());
    let _guard = tracing::subscriber::set_default(subscriber);

    let response = app
        .oneshot(request("/health/ready"))
        .await
        .expect("readiness response");
    // The test state has no PostgreSQL/Kafka clients{% if feature_redis %} and only a Redis client{% endif %}.
    assert_eq!(response.status(), 200);

    let spans = capture.spans.lock().expect("capture lock");
    let handler = spans
        .iter()
        .find(|span| span.name == "health.readiness")
        .expect("health.readiness span");
    {% if feature_redis %}
    let redis = spans
        .iter()
        .find(|span| span.name == "redis.ping")
        .expect("redis.ping span");

    assert_eq!(
        redis.parent.as_ref(),
        Some(&handler.id),
        "redis.ping should be a child of health.readiness"
    );
    {% else %}
    assert!(
        spans.iter().all(|span| !span.name.contains("ping")),
        "stateless readiness must not create dependency ping spans (readiness span: {})",
        handler.name
    );
    {% endif %}
}

{% if feature_s3 %}
#[tokio::test]
async fn s3_operations_are_children_of_the_handler_span() {
    let mut state = common::create_test_state().await;
    state.storage = opendal::Operator::new(opendal::services::Memory::default())
        .expect("memory operator");

    let app = create_router(state).layer(axum::middleware::from_fn(inject_connect_info));

    let capture = SpanCapture::default();
    let subscriber = tracing_subscriber::registry()
        .with(LevelFilter::TRACE)
        .with(capture.clone());
    let _guard = tracing::subscriber::set_default(subscriber);

    let response = app
        .oneshot(
            Request::builder()
                .method("POST")
                .uri("/api/v1/storage/example")
                .body(Body::empty())
                .expect("request"),
        )
        .await
        .expect("storage response");
    assert_eq!(response.status(), 200);

    let spans = capture.spans.lock().expect("capture lock");
    let handler = spans
        .iter()
        .find(|span| span.name == "handler.storage_example")
        .expect("handler.storage_example span");

    for name in ["s3.put_object", "s3.get_object", "s3.delete_object"] {
        let child = spans
            .iter()
            .find(|span| span.name == name)
            .unwrap_or_else(|| panic!("missing {name} span"));
        assert_eq!(
            child.parent.as_ref(),
            Some(&handler.id),
            "{name} should be a child of handler.storage_example"
        );
    }
}
{% endif %}

#[tokio::test]
async fn request_id_is_recorded_on_the_http_span() {
    let state = common::create_test_state().await;
    let app = create_router(state);

    let capture = SpanCapture::default();
    let subscriber = tracing_subscriber::registry()
        .with(LevelFilter::TRACE)
        .with(capture.clone());
    let _guard = tracing::subscriber::set_default(subscriber);

    let request = Request::builder()
        .uri("/health/live")
        .header("x-request-id", "tracing-test-request-id")
        .body(Body::empty())
        .expect("request");

    let response = app.oneshot(request).await.expect("liveness response");
    assert_eq!(
        response
            .headers()
            .get("x-request-id")
            .and_then(|value| value.to_str().ok()),
        Some("tracing-test-request-id")
    );

    let spans = capture.spans.lock().expect("capture lock");
    let http_span = spans
        .iter()
        .find(|span| span.name == "http.request")
        .expect("http.request span");

    assert_eq!(
        http_span.fields.get("request_id").map(String::as_str),
        Some("tracing-test-request-id")
    );
}
