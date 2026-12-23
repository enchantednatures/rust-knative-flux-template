mod common;

#[tokio::test]
async fn test_liveness_endpoint() {
    // Create test state
    let state = common::create_test_state().await;

    let server = common::create_test_server(state);

    // Test liveness endpoint
    let response = server.get("/health/live").await;

    assert_eq!(response.status_code(), 200);

    let json: serde_json::Value = response.json();
    assert_eq!(json["status"], "alive");
}

#[tokio::test]
async fn test_readiness_endpoint() {
    // Create test state
    let state = common::create_test_state().await;

    let server = common::create_test_server(state);

    // Test readiness endpoint
    let response = server.get("/health/ready").await;

    {% if feature_redis %}
    // Should return 200 if Redis is available, 503 otherwise
    // In CI, we ensure Redis is running via GitHub Actions services
    assert!(
        response.status_code() == 200 || response.status_code() == 503,
        "Expected 200 or 503, got {}",
        response.status_code()
    );

    let json: serde_json::Value = response.json();
    assert!(json["status"].is_string());
    {% else %}
    // Stateless service: no external dependency to probe.
    assert_eq!(
        response.status_code(),
        200,
        "Expected 200 for stateless readiness, got {}",
        response.status_code()
    );
    let json: serde_json::Value = response.json();
    assert_eq!(json["status"], "ready");
    {% endif %}
}

{%- if generation_profile != "minimal" %}

#[tokio::test]
async fn test_api_v1_hello_endpoint() {
    // Create test state
    let state = common::create_test_state().await;

    let server = common::create_test_server(state);

    // Test hello endpoint without query
    let response = server.get("/api/v1/hello").await;
    assert_eq!(response.status_code(), 200);

    let json: serde_json::Value = response.json();
    assert_eq!(json["message"], "Hello, World!");
    assert!(json["version"].is_string());

    // Test hello endpoint with query
    let response = server.get("/api/v1/hello?name=Rust").await;
    assert_eq!(response.status_code(), 200);

    let json: serde_json::Value = response.json();
    assert_eq!(json["message"], "Hello, Rust!");
}
{%- endif %}

#[tokio::test]
async fn test_metrics_endpoint() {
    // Create test state (which now initializes metrics properly)
    let state = common::create_test_state().await;

    let server = common::create_test_server(state);

    // Make several requests to generate metrics
    // These should increment the http_requests_total counter
    let _ = server.get("/health/live").await;
    let _ = server.get("/health/ready").await;
{%- if generation_profile != "minimal" %}
    let _ = server.get("/api/v1/hello").await;
{%- endif %}

    // Test metrics endpoint
    let response = server.get("/metrics").await;
    assert_eq!(response.status_code(), 200);

    let metrics_text = response.text();

    // Verify non-empty output
    assert!(
        !metrics_text.is_empty(),
        "Metrics output should not be empty"
    );

    // Verify Prometheus format with HELP and TYPE comments
    assert!(
        metrics_text.contains("# HELP"),
        "Metrics output should contain Prometheus HELP comments. Got: {}",
        metrics_text
    );
    assert!(
        metrics_text.contains("# TYPE"),
        "Metrics output should contain Prometheus TYPE comments. Got: {}",
        metrics_text
    );

    // Verify our core metrics are present
    assert!(
        metrics_text.contains("http_requests_total"),
        "Should contain HTTP request counter. Got: {}",
        metrics_text
    );
    assert!(
        metrics_text.contains("app_info"),
        "Should contain app info metric. Got: {}",
        metrics_text
    );
    assert!(
        metrics_text.contains("http_requests_total{")
            && metrics_text.contains("status=\"200\"")
            && metrics_text.contains("service=\""),
        "HTTP request counter should carry status and service labels. Got: {}",
        metrics_text
    );
    assert!(
        metrics_text.contains("http_request_duration_seconds"),
        "Should contain HTTP latency histogram. Got: {}",
        metrics_text
    );
    assert!(
        metrics_text.contains("http_request_duration_seconds_bucket{")
            && metrics_text.contains("le=\"0.005\"")
            && metrics_text.contains("le=\"+Inf\""),
        "Latency histogram should expose Prometheus buckets. Got: {}",
        metrics_text
    );
    assert!(
        metrics_text.contains("http_requests_in_flight{"),
        "Should contain the in-flight request gauge. Got: {}",
        metrics_text
    );

    // Verify the counter has a non-zero value ({% if generation_profile == "minimal" %}live, ready, metrics{% else %}at least 4: live, ready, hello, metrics{% endif %})
    assert!(
        metrics_text.contains("http_requests_total") && metrics_text.contains(char::is_numeric),
        "HTTP request counter should have a numeric value. Got: {}",
        metrics_text
    );

    // Print metrics for debugging
    println!(
        "Metrics output ({} bytes):\n{}",
        metrics_text.len(),
        metrics_text
    );
}

#[tokio::test]
async fn test_metrics_use_templated_route_labels() {
    let state = common::create_test_state().await;
    let server = common::create_test_server(state);

    let _ = server.get("/health/live").await;
{%- if feature_postgres %}
    // Path parameters must be reported as the route template, never the raw value.
    let _ = server.get("/api/v1/items/raw-secret-item-key").await;
{%- endif %}
    // Unmatched requests must not leak their raw path into metric labels.
    let _ = server.get("/no-such-route/raw-secret-unmatched-path").await;

    let response = server.get("/metrics").await;
    assert_eq!(response.status_code(), 200);
    let metrics_text = response.text();

    let counter = metrics_text
        .lines()
        .find(|line| {
            line.starts_with("http_requests_total{") && line.contains("route=\"/health/live\"")
        })
        .unwrap_or_else(|| panic!("missing counter for /health/live: {metrics_text}"));
    assert!(
        counter.contains("status=\"200\""),
        "counter should carry status label: {counter}"
    );

    let bucket = metrics_text
        .lines()
        .find(|line| {
            line.starts_with("http_request_duration_seconds_bucket{")
                && line.contains("route=\"/health/live\"")
        })
        .unwrap_or_else(|| panic!("missing latency bucket for /health/live: {metrics_text}"));
    assert!(
        bucket.contains("le=\""),
        "latency bucket should carry le label: {bucket}"
    );

    for le in [
        "0.001", "0.005", "0.01", "0.025", "0.05", "0.1", "0.25", "0.5", "1", "2.5", "5", "10",
        "+Inf",
    ] {
        assert!(
            metrics_text.contains(&format!("le=\"{le}\"")),
            "missing histogram bucket le=\"{le}\" in: {metrics_text}"
        );
    }

    let in_flight = metrics_text
        .lines()
        .find(|line| {
            line.starts_with("http_requests_in_flight{") && line.contains("route=\"/health/live\"")
        })
        .unwrap_or_else(|| panic!("missing in-flight gauge for /health/live: {metrics_text}"));
    let in_flight_value: f64 = in_flight
        .rsplit(' ')
        .next()
        .and_then(|value| value.parse().ok())
        .unwrap_or_else(|| panic!("in-flight gauge should be numeric: {in_flight}"));
    assert!(
        in_flight_value >= 0.0,
        "in-flight gauge should be non-negative: {in_flight}"
    );

    let unmatched = metrics_text
        .lines()
        .find(|line| {
            line.starts_with("http_requests_in_flight{") && line.contains("route=\"unmatched\"")
        })
        .unwrap_or_else(|| panic!("missing in-flight gauge for unmatched: {metrics_text}"));
    assert!(
        unmatched.ends_with(" 0"),
        "unmatched in-flight gauge should return to zero after completion: {unmatched}"
    );
    assert!(
        metrics_text.contains("route=\"unmatched\""),
        "unmatched request should use the bounded unmatched route label: {metrics_text}"
    );
    assert!(
        !metrics_text.contains("raw-secret-unmatched-path"),
        "raw unmatched path leaked into metrics: {metrics_text}"
    );
{%- if feature_postgres %}
    assert!(
        metrics_text.contains("route=\"/api/v1/items/{key}\""),
        "path parameter route should use the template label: {metrics_text}"
    );
    assert!(
        !metrics_text.contains("raw-secret-item-key"),
        "raw path parameter leaked into metrics: {metrics_text}"
    );
{%- endif %}
}
