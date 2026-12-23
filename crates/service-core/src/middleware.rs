//! HTTP middleware for cross-cutting concerns
//!
//! Provides:
//! - Request ID propagation for distributed tracing
//! - Security headers for HTTP responses
//! - Prometheus HTTP metrics with bounded route labels
//! - Request/response logging with contextual fields

use std::time::Instant;

use axum::{
    body::Body,
    extract::{MatchedPath, Request},
    http::HeaderValue,
    middleware::Next,
    response::Response,
};
use metrics::{counter, gauge, histogram};
use uuid::Uuid;

/// Request ID header name (standard header for request correlation)
pub const REQUEST_ID_HEADER: &str = "x-request-id";

/// Route label used for requests that did not match a registered route.
///
/// Raw request paths are never used as metric labels: they can contain
/// user-controlled values and would make Prometheus cardinality unbounded.
pub const UNMATCHED_ROUTE: &str = "unmatched";

/// Records Prometheus HTTP request metrics using the matched route template.
///
/// `route` is axum's [`MatchedPath`] (for example `/api/v1/items/{key}`),
/// never the raw request path. Unmatched requests use [`UNMATCHED_ROUTE`].
/// The same bounded label set is attached to the request counter, latency
/// histogram, and in-flight gauge.
///
/// Timing and the in-flight gauge cover handler execution up to the response
/// headers. For streaming bodies (for example the SSE route) the handler
/// returns after the stream is established; use the stream-specific gauge
/// (`stream_connections_active`) to observe open connections.
pub async fn metrics_middleware(req: Request<Body>, next: Next) -> Response {
    let route = req
        .extensions()
        .get::<MatchedPath>()
        .map(|matched| matched.as_str().to_owned())
        .unwrap_or_else(|| UNMATCHED_ROUTE.to_owned());

    let start = Instant::now();
    gauge!("http_requests_in_flight", "route" => route.clone()).increment(1.0);
    let _in_flight = InFlightGuard { route: route.clone() };

    let response = next.run(req).await;
    let status = response.status().as_u16().to_string();

    counter!(
        "http_requests_total",
        "route" => route.clone(),
        "status" => status.clone()
    )
    .increment(1);
    histogram!(
        "http_request_duration_seconds",
        "route" => route,
        "status" => status
    )
    .record(start.elapsed().as_secs_f64());
    tracing::debug!("HTTP request counted with route, status, and duration");
    response
}

/// Decrements the in-flight gauge even if the request future is cancelled.
struct InFlightGuard {
    route: String,
}

impl Drop for InFlightGuard {
    fn drop(&mut self) {
        gauge!("http_requests_in_flight", "route" => self.route.clone()).decrement(1.0);
    }
}

/// Extract or generate a request ID for distributed tracing
///
/// This middleware:
/// 1. Checks for an existing request ID in the request headers (from upstream)
/// 2. Generates a new UUID if not present
/// 3. Adds the request ID to **both** the request and response headers
///
/// It must be installed as the outermost layer so [`crate::observability::make_http_span`]
/// can read the request header and record it on the `http.request` span.
///
/// # Example
/// ```
/// use axum::Router;
/// use service_core::middleware::request_id_middleware;
///
/// let app: Router = Router::new()
///     .layer(axum::middleware::from_fn(request_id_middleware));
/// ```
pub async fn request_id_middleware(mut req: Request<Body>, next: Next) -> Response {
    // Extract existing request ID or generate new one
    let request_id = req
        .headers()
        .get(REQUEST_ID_HEADER)
        .and_then(|value| value.to_str().ok())
        .map(|s| s.to_string())
        .unwrap_or_else(|| Uuid::new_v4().to_string());

    // Put the ID on the request so the HTTP tracing span can record it.
    if let Ok(header_value) = HeaderValue::from_str(&request_id) {
        req.headers_mut().insert(REQUEST_ID_HEADER, header_value);
    }

    // Execute the request
    let mut response = next.run(req).await;

    // Add request ID to response headers
    if let Ok(header_value) = HeaderValue::from_str(&request_id) {
        response
            .headers_mut()
            .insert(REQUEST_ID_HEADER, header_value);
    }

    response
}

/// Security headers middleware
///
/// Adds essential security headers to all HTTP responses:
/// - X-Content-Type-Options: nosniff
/// - X-Frame-Options: DENY
/// - X-XSS-Protection: 1; mode=block
/// - Strict-Transport-Security (HSTS)
/// - Content-Security-Policy
/// - Referrer-Policy
/// - Permissions-Policy
///
/// # Example
/// ```
/// use axum::Router;
/// use service_core::middleware::security_headers_middleware;
///
/// let app: Router = Router::new()
///     .layer(axum::middleware::from_fn(security_headers_middleware));
/// ```
pub async fn security_headers_middleware(req: Request<Body>, next: Next) -> Response {
    let mut response = next.run(req).await;

    // Prevent MIME type sniffing
    response.headers_mut().insert(
        "X-Content-Type-Options",
        HeaderValue::from_static("nosniff"),
    );

    // Prevent clickjacking
    response
        .headers_mut()
        .insert("X-Frame-Options", HeaderValue::from_static("DENY"));

    // Enable XSS filter in browsers
    response.headers_mut().insert(
        "X-XSS-Protection",
        HeaderValue::from_static("1; mode=block"),
    );

    // HSTS - force HTTPS (only in production)
    // Note: In production, adjust max-age appropriately (e.g., 31536000 for 1 year)
    response.headers_mut().insert(
        "Strict-Transport-Security",
        HeaderValue::from_static("max-age=31536000; includeSubDomains"),
    );

    // Content Security Policy - restrict resource loading
    response.headers_mut().insert(
        "Content-Security-Policy",
        HeaderValue::from_static("default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'; connect-src 'self'; media-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self';"),
    );

    // Referrer Policy
    response.headers_mut().insert(
        "Referrer-Policy",
        HeaderValue::from_static("strict-origin-when-cross-origin"),
    );

    // Permissions Policy - restrict browser features
    response.headers_mut().insert(
        "Permissions-Policy",
        HeaderValue::from_static("accelerometer=(), camera=(), geolocation=(), gyroscope=(), magnetometer=(), microphone=(), payment=(), usb=()"),
    );

    response
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::Router;
    use axum::routing::get;
    use tower::ServiceExt;

    async fn test_handler() -> &'static str {
        "OK"
    }

    #[tokio::test]
    async fn test_request_id_generation() {
        let app = Router::new()
            .route("/test", get(test_handler))
            .layer(axum::middleware::from_fn(request_id_middleware));

        let response = app
            .oneshot(
                axum::http::Request::builder()
                    .uri("/test")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();

        // Check that response has request ID header
        assert!(response.headers().contains_key(REQUEST_ID_HEADER));
        let request_id = response
            .headers()
            .get(REQUEST_ID_HEADER)
            .unwrap()
            .to_str()
            .unwrap();
        assert!(!request_id.is_empty());
        // Should be a valid UUID
        assert!(Uuid::parse_str(request_id).is_ok());
    }

    #[tokio::test]
    async fn test_request_id_propagation() {
        let app = Router::new()
            .route("/test", get(test_handler))
            .layer(axum::middleware::from_fn(request_id_middleware));

        let existing_id = "test-request-id-123";
        let response = app
            .oneshot(
                axum::http::Request::builder()
                    .uri("/test")
                    .header(REQUEST_ID_HEADER, existing_id)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();

        // Should preserve existing request ID
        let request_id = response
            .headers()
            .get(REQUEST_ID_HEADER)
            .unwrap()
            .to_str()
            .unwrap();
        assert_eq!(request_id, existing_id);
    }

    #[tokio::test]
    async fn test_security_headers() {
        let app = Router::new()
            .route("/test", get(test_handler))
            .layer(axum::middleware::from_fn(security_headers_middleware));

        let response = app
            .oneshot(
                axum::http::Request::builder()
                    .uri("/test")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();

        // Check all security headers are present
        assert_eq!(
            response.headers().get("X-Content-Type-Options").unwrap(),
            "nosniff"
        );
        assert_eq!(response.headers().get("X-Frame-Options").unwrap(), "DENY");
        assert_eq!(
            response.headers().get("X-XSS-Protection").unwrap(),
            "1; mode=block"
        );
        assert!(
            response
                .headers()
                .get("Strict-Transport-Security")
                .unwrap()
                .to_str()
                .unwrap()
                .contains("max-age=")
        );
        assert!(response.headers().get("Content-Security-Policy").is_some());
        assert!(response.headers().get("Referrer-Policy").is_some());
    }
}
