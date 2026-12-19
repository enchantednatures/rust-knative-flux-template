use std::net::SocketAddr;
use std::sync::OnceLock;

use axum::body::Body;
use axum::extract::ConnectInfo;
use axum::http::Request;
use axum::middleware::Next;
use axum::response::Response;
use axum_test::TestServer;

use {{ crate_name }}::observability;
use {{ crate_name }}::state::AppState;

use metrics_exporter_prometheus::PrometheusHandle;
{%- if feature_s3 %}

use opendal::Operator;
{%- endif %}

/// The global metrics recorder can only be installed once per process, but
/// every test calls `create_test_state`. Share the first installed handle.
static METRICS_HANDLE: OnceLock<PrometheusHandle> = OnceLock::new();

{% if feature_redis %}
/// Resolve the Redis URL used by the tests (same default as the app config).
pub fn redis_url() -> String {
    std::env::var("APP__REDIS__URL").unwrap_or_else(|_| "redis://localhost:6379".to_string())
}
{% endif %}

{% if feature_redis %}
/// Create a test AppState with a Redis connection.
/// For integration tests, use a real Redis instance (e.g., via docker-compose or testcontainers).
{% else %}
/// Create a stateless test AppState.
{% endif %}
pub async fn create_test_state() -> AppState {
    {% if feature_redis %}
    let client = redis::Client::open(redis_url()).expect("Failed to create Redis client");
    let conn = client
        .get_multiplexed_async_connection()
        .await
        .expect("Failed to connect to Redis");
    {% endif %}

    // Initialize metrics properly (same as production) to ensure tests match runtime behavior
    let metrics_handle = METRICS_HANDLE
        .get_or_init(|| {
            observability::init_metrics(env!("CARGO_PKG_NAME"))
                .expect("Failed to initialize metrics")
        })
        .clone();

    AppState::builder({% if feature_redis %}conn, {% endif %}metrics_handle){%- if feature_s3 %}.storage(create_test_storage()){%- endif %}{%- if feature_kafka %}.kafka_publisher(None){%- endif %}{%- if feature_postgres %}.postgres(None){%- endif %}.build().expect("Failed to build test AppState")
}

{% if feature_redis and feature_s3 and feature_bucket_notifications %}
/// Return true when the configured Redis instance accepts a connection.
///
/// The bucket-notification event test exercises the handler and only needs
/// Redis because `create_test_state` builds the shared app state. Treat an
/// unreachable Redis as a skip so plain `cargo test` works on developer
/// machines; the live-infra integration job runs the test with Redis up.
#[allow(dead_code)] // Only the bucket-notification test binary calls this.
pub async fn redis_reachable() -> bool {
    let Ok(client) = redis::Client::open(redis_url()) else {
        return false;
    };
    matches!(
        tokio::time::timeout(
            std::time::Duration::from_secs(2),
            client.get_multiplexed_async_connection(),
        )
        .await,
        Ok(Ok(_))
    )
}
{% endif %}

/// Build a `TestServer` for the app router with a synthetic peer address.
///
/// The rate limiter (`tower_governor`) reads the client IP from the
/// `ConnectInfo` request extension that `axum::serve` inserts at runtime;
/// `axum-test`'s mocked transport does not, so inject a loopback address.
#[allow(dead_code)]
pub fn create_test_server(state: AppState) -> TestServer {
    let app = {{ crate_name }}::routes::create_router(state)
        .layer(axum::middleware::from_fn(inject_connect_info));
    TestServer::new(app).expect("Failed to create test server")
}

#[allow(dead_code)]
async fn inject_connect_info(mut request: Request<Body>, next: Next) -> Response {
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([127, 0, 0, 1], 0))));
    next.run(request).await
}
{%- if feature_s3 %}

/// Create a test storage operator pointing to local RustFS
fn create_test_storage() -> Operator {
    let builder = opendal::services::S3::default()
        .endpoint("http://localhost:9000")
        .bucket("data")
        .region("us-east-1");

    Operator::new(builder).unwrap()
}
{%- endif %}
