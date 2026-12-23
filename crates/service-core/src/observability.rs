use std::collections::HashMap;
use std::fmt;
use std::time::Duration;

use axum::extract::MatchedPath;
use axum::http::{HeaderMap, Request, Response};
use metrics::{describe_counter, describe_gauge, describe_histogram};
use metrics_exporter_prometheus::{Matcher, PrometheusBuilder, PrometheusHandle};
use opentelemetry::propagation::{Extractor, Injector, TextMapCompositePropagator};
use opentelemetry::trace::TraceContextExt;
use opentelemetry::{Context, global, trace::TracerProvider};
use opentelemetry_otlp::WithExportConfig;
use opentelemetry_sdk::trace::Sampler;
use opentelemetry_sdk::{Resource, propagation::TraceContextPropagator, trace::SdkTracerProvider};
// Zipkin's B3 propagator is deprecated upstream in favour of OTLP, but Knative
// still injects B3 headers, so the propagator remains required here.
#[allow(deprecated)]
use opentelemetry_zipkin::Propagator as B3Propagator;
use tracing::{Span, Subscriber};
use tracing_opentelemetry::{OpenTelemetrySpanExt, get_otel_context};
use tracing_subscriber::fmt::FmtContext;
use tracing_subscriber::fmt::format::{Format, FormatEvent, FormatFields, Json, Writer};
use tracing_subscriber::registry::LookupSpan;
use tracing_subscriber::{EnvFilter, layer::SubscriberExt, util::SubscriberInitExt};

use crate::config::TelemetryConfig;
use crate::middleware::REQUEST_ID_HEADER;

/// Initialize metrics collection with Prometheus export
///
/// Returns a PrometheusHandle that can be used to render metrics at the /metrics endpoint.
///
/// Sets up Prometheus metrics for:
/// - http_requests_total: Counter for HTTP requests (status + route labels)
/// - http_request_duration_seconds: Histogram for HTTP latency (status + route labels)
/// - http_requests_in_flight: Gauge for active HTTP requests (route label)
/// - kafka_events_published_total: Counter for successfully published events
/// - kafka_events_failed_total: Counter for failed publish attempts
/// - kafka_publish_latency_ms: Histogram for publishing latency
///
/// Histogram buckets are configured explicitly so the exporter renders true
/// Prometheus histograms (`_bucket`/`_sum`/`_count`) instead of summaries.
///
/// Kafka metrics are tagged with:
/// - topic: The Kafka topic where events are published
/// - error_type: Type of error (broker_unreachable, publish_failed, etc.)
///
/// `service_name` is recorded as the global `service` label (pass the
/// application package name so dashboards stay stable across the refactor).
pub fn init_metrics(service_name: &str) -> anyhow::Result<PrometheusHandle> {
    // Initialize the metrics-exporter-prometheus and get the handle for
    // rendering. Buckets turn distributions into true Prometheus histograms:
    // without them the exporter renders summaries and `_bucket` series (used by
    // histogram_quantile and the generated dashboard) never exist.
    let handle = PrometheusBuilder::new()
        .set_buckets(&[
            0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0,
        ])?
        // Kafka publish latency is recorded in milliseconds, not seconds.
        .set_buckets_for_metric(
            Matcher::Suffix("kafka_publish_latency_ms".to_string()),
            &[
                1.0, 5.0, 10.0, 25.0, 50.0, 100.0, 250.0, 500.0, 1000.0, 2500.0, 5000.0,
            ],
        )?
        .add_global_label("service", service_name)
        .install_recorder()?;

    // Pre-register metrics with descriptions to ensure Prometheus format is emitted
    // even before any requests are made
    describe_counter!("http_requests_total", "Total number of HTTP requests");
    describe_histogram!(
        "http_request_duration_seconds",
        "HTTP request latency in seconds"
    );
    describe_gauge!(
        "http_requests_in_flight",
        "Number of HTTP requests currently being processed"
    );
    describe_counter!("app_info", "Application information and version");

    #[cfg(feature = "s3")]
    {
        describe_counter!(
            "bucket_notifications_received_total",
            "Total number of Ceph RGW bucket notifications received, by S3 event type and Kafka topic"
        );
    }
    #[cfg(feature = "kafka")]
    {
        describe_counter!(
            "kafka_events_published_total",
            "Total number of Kafka events published successfully"
        );
        describe_counter!(
            "kafka_events_failed_total",
            "Total number of Kafka event publish failures"
        );
        describe_histogram!(
            "kafka_publish_latency_ms",
            "Kafka event publishing latency in milliseconds"
        );
    }

    // Record an initial metric to ensure the exporter has something to render
    let app_info = metrics::counter!("app_info");
    app_info.increment(1);

    tracing::info!("Prometheus metrics exporter initialized");
    Ok(handle)
}

/// Extract the remote trace context from incoming HTTP headers.
///
/// Uses the process-wide composite propagator installed by [`init_telemetry`],
/// which understands both W3C `traceparent` and Zipkin B3 headers. Knative's
/// activator and queue-proxy inject B3 headers, so extracting them here is what
/// connects the application trace to the platform trace.
pub fn extract_remote_context(headers: &HeaderMap) -> Context {
    struct HeaderExtractor<'a>(&'a HeaderMap);

    impl Extractor for HeaderExtractor<'_> {
        fn get(&self, key: &str) -> Option<&str> {
            self.0.get(key).and_then(|value| value.to_str().ok())
        }

        fn keys(&self) -> Vec<&str> {
            self.0.keys().map(|key| key.as_str()).collect()
        }
    }

    global::get_text_map_propagator(|propagator| propagator.extract(&HeaderExtractor(headers)))
}

/// Build the server-side HTTP span used by `tower_http::trace::TraceLayer`.
///
/// This is installed as the outermost tracing layer, so every handler span
/// (and every operation span created with `.instrument()`) becomes a child of
/// `http.request`. The span carries OpenTelemetry HTTP semantic-convention
/// fields and is parented to the incoming W3C/B3 context when present.
///
/// `/metrics` is excluded: Prometheus scrapes every few seconds and would
/// otherwise dominate the trace volume.
pub fn make_http_span<B>(request: &Request<B>) -> Span {
    if request.uri().path() == "/metrics" {
        return Span::none();
    }

    let route = request
        .extensions()
        .get::<MatchedPath>()
        .map(|matched| matched.as_str().to_owned())
        .unwrap_or_else(|| request.uri().path().to_owned());
    let otel_name = format!("{} {}", request.method(), route);

    let span = tracing::info_span!(
        "http.request",
        otel.name = %otel_name,
        otel.kind = "server",
        http.request.method = %request.method(),
        url.path = %request.uri().path(),
        url.query = tracing::field::Empty,
        http.route = %route,
        request_id = tracing::field::Empty,
        http.response.status_code = tracing::field::Empty,
        otel.status_code = tracing::field::Empty,
    );

    if let Some(query) = request.uri().query() {
        span.record("url.query", query);
    }

    if let Some(request_id) = request
        .headers()
        .get(REQUEST_ID_HEADER)
        .and_then(|value| value.to_str().ok())
    {
        span.record("request_id", request_id);
    }

    let parent = extract_remote_context(request.headers());
    if parent.span().span_context().is_valid() {
        // `set_parent` only has an effect when the OpenTelemetry layer is
        // installed (OTLP configured); ignore the error otherwise.
        let _ = span.set_parent(parent);
    }

    span
}

/// Record the response status and latency on the HTTP span.
///
/// `tower_http::trace::TraceLayer` calls this when the response headers are
/// produced. The completion event replaces the ad-hoc request logging that
/// used to live in `request_id_middleware`, so it carries the span context
/// (including `request_id` and `trace_id`).
pub fn on_http_response<B>(response: &Response<B>, latency: Duration, span: &Span) {
    if span.is_disabled() {
        return;
    }

    let status = response.status();
    span.record("http.response.status_code", status.as_u16());
    if status.is_server_error() {
        span.record("otel.status_code", "ERROR");
    }

    tracing::info!(
        parent: span,
        status = status.as_u16(),
        latency_ms = latency.as_millis() as u64,
        "request completed"
    );
}

/// Return the W3C `traceparent` value for the currently active span.
///
/// Used by the Kafka publisher to propagate the trace into published
/// CloudEvents (both the event field and the Kafka record header).
pub fn current_traceparent() -> Option<String> {
    struct HeaderInjector<'a>(&'a mut HashMap<String, String>);

    impl Injector for HeaderInjector<'_> {
        fn set(&mut self, key: &str, value: String) {
            self.0.insert(key.to_owned(), value);
        }
    }

    let context = Span::current().context();
    let mut headers = HashMap::new();
    global::get_text_map_propagator(|propagator| {
        propagator.inject_context(&context, &mut HeaderInjector(&mut headers))
    });
    headers.remove("traceparent")
}

/// JSON event formatter that adds `trace_id` and `span_id` to every event.
///
/// The plain JSON formatter does not include the OpenTelemetry identifiers, so
/// correlating logs with Jaeger required matching timestamps. The IDs come from
/// the active span's [`OtelData`] extension; events emitted outside a span are
/// left untouched.
#[derive(Debug)]
pub struct JsonTraceIds {
    inner: Format<Json>,
}

impl Default for JsonTraceIds {
    fn default() -> Self {
        Self {
            inner: tracing_subscriber::fmt::format::json()
                .with_target(true)
                .with_thread_ids(true),
        }
    }
}

impl<S, N> FormatEvent<S, N> for JsonTraceIds
where
    S: Subscriber + for<'a> LookupSpan<'a>,
    N: for<'a> FormatFields<'a> + 'static,
{
    fn format_event(
        &self,
        ctx: &FmtContext<'_, S, N>,
        mut writer: Writer<'_>,
        event: &tracing::Event<'_>,
    ) -> fmt::Result {
        let mut buffer = String::new();
        self.inner
            .format_event(ctx, Writer::new(&mut buffer), event)?;

        let ids = ctx.lookup_current().and_then(|span| {
            // `OtelData` became private in tracing-opentelemetry 0.34; this
            // public accessor returns the span's OpenTelemetry context.
            let otel_context = tracing::dispatcher::get_default(|dispatch| {
                get_otel_context(&span.id(), dispatch)
            })?;
            let span_context = otel_context.span().span_context().clone();
            span_context.is_valid().then(|| {
                (
                    span_context.trace_id().to_string(),
                    span_context.span_id().to_string(),
                )
            })
        });

        let buffer = match ids {
            Some((trace_id, span_id)) => inject_trace_ids(&buffer, &trace_id, &span_id),
            None => buffer,
        };

        writer.write_str(buffer.trim_end())?;
        writer.write_str("\n")
    }
}

/// Insert `trace_id`/`span_id` fields into a serialized JSON log line.
fn inject_trace_ids(json: &str, trace_id: &str, span_id: &str) -> String {
    let trimmed = json.trim_end();
    let Some(brace) = trimmed.rfind('}') else {
        return json.to_owned();
    };

    let mut output = String::with_capacity(trimmed.len() + 64);
    output.push_str(&trimmed[..brace]);
    output.push_str(&format!(
        ",\"trace_id\":\"{trace_id}\",\"span_id\":\"{span_id}\""
    ));
    output.push_str(&trimmed[brace..]);
    output
}

/// Parse the `telemetry.sampler` configuration value.
fn parse_sampler(value: &str) -> anyhow::Result<Sampler> {
    let normalized = value.trim().to_ascii_lowercase();
    match normalized.as_str() {
        "" | "parentbased_always_on" => Ok(Sampler::ParentBased(Box::new(Sampler::AlwaysOn))),
        "always" | "always_on" => Ok(Sampler::AlwaysOn),
        "never" | "always_off" => Ok(Sampler::AlwaysOff),
        "parentbased_always_off" => Ok(Sampler::ParentBased(Box::new(Sampler::AlwaysOff))),
        other if other.starts_with("ratio:") => {
            let ratio = other["ratio:".len()..].parse::<f64>().map_err(|error| {
                anyhow::anyhow!("invalid telemetry.sampler ratio {other:?}: {error}")
            })?;
            if !(0.0..=1.0).contains(&ratio) {
                anyhow::bail!("telemetry.sampler ratio must be between 0.0 and 1.0");
            }
            Ok(Sampler::ParentBased(Box::new(Sampler::TraceIdRatioBased(
                ratio,
            ))))
        }
        other => anyhow::bail!(
            "invalid telemetry.sampler {other:?}; expected always_on, always_off, \
             parentbased_always_on, parentbased_always_off, or ratio:<0.0-1.0>"
        ),
    }
}

/// Initialize OpenTelemetry with B3 propagation for Knative compatibility
///
/// # Critical: Knative Trace Propagation
///
/// Knative's infrastructure (activator, queue-proxy) uses Zipkin B3 headers for tracing:
/// - X-B3-TraceId
/// - X-B3-SpanId
/// - X-B3-ParentSpanId
/// - X-B3-Sampled
///
/// Without B3 propagation, your application traces will be DISCONNECTED from
/// Knative's infrastructure traces.
///
/// Solution: Use a composite propagator that supports BOTH:
/// 1. W3C TraceContext (modern standard)
/// 2. B3 (Zipkin/Knative compatibility)
///
/// This ensures traces propagate correctly through:
/// External Client -> Knative Ingress -> Activator -> Queue-Proxy -> Your App
pub fn init_telemetry(config: &TelemetryConfig) -> anyhow::Result<Option<SdkTracerProvider>> {
    // =========================================================================
    // CRITICAL: Composite Propagator for Knative Compatibility
    // =========================================================================
    // Zipkin's B3 propagator is deprecated upstream, but Knative still uses
    // B3 headers, so keep it alongside W3C TraceContext.
    #[allow(deprecated)]
    let composite_propagator = TextMapCompositePropagator::new(vec![
        Box::new(TraceContextPropagator::new()), // W3C standard
        Box::new(B3Propagator::new()),           // Zipkin/Knative B3
    ]);
    global::set_text_map_propagator(composite_propagator);

    let sampler = parse_sampler(&config.sampler)?;

    // Build OTLP exporter if endpoint is configured
    let tracer_provider = if let Some(ref endpoint) = config.otlp_endpoint {
        // OpenTelemetry 0.33: New exporter builder API, no runtime parameter needed
        let exporter = opentelemetry_otlp::SpanExporter::builder()
            .with_tonic()
            .with_endpoint(endpoint.as_str())
            .build()
            .map_err(|e| anyhow::anyhow!("Failed to create OTLP exporter: {}", e))?;

        // OpenTelemetry 0.33: Use SdkTracerProvider, no runtime parameter for batch exporter
        let provider = SdkTracerProvider::builder()
            .with_sampler(sampler)
            .with_resource(
                Resource::builder()
                    .with_service_name(config.service_name.clone())
                    .build(),
            )
            .with_batch_exporter(exporter)
            .build();

        Some(provider)
    } else {
        None
    };

    // Set up tracing subscriber
    let env_filter =
        EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new(&config.log_level));

    // `.json()` also selects `JsonFields`, which the custom formatter relies
    // on to serialize event fields as a JSON object. Display options are
    // configured on the inner `Format<Json>` in `JsonTraceIds::default`.
    let fmt_layer = tracing_subscriber::fmt::layer()
        .json()
        .event_format(JsonTraceIds::default());

    let registry = tracing_subscriber::registry()
        .with(env_filter)
        .with(fmt_layer);

    // Log after the subscriber is installed; anything emitted before `.init()`
    // is silently dropped.
    if let Some(provider) = tracer_provider {
        let tracer = provider.tracer(config.service_name.clone());
        // Clone and set globally, return original for shutdown
        global::set_tracer_provider(provider.clone());
        let telemetry_layer = tracing_opentelemetry::layer().with_tracer(tracer);
        registry.with(telemetry_layer).init();
        tracing::info!(
            otlp_endpoint = ?config.otlp_endpoint,
            sampler = %config.sampler,
            "Telemetry initialized"
        );
        Ok(Some(provider))
    } else {
        registry.init();
        tracing::info!(
            otlp_endpoint = ?config.otlp_endpoint,
            sampler = %config.sampler,
            "Telemetry initialized without OTLP exporter"
        );
        Ok(None)
    }
}

/// Shutdown telemetry gracefully
///
/// OpenTelemetry 0.33: Explicitly shutdown the tracer provider instead of using global
pub fn shutdown_telemetry(provider: Option<SdkTracerProvider>) {
    if let Some(provider) = provider
        && let Err(e) = provider.shutdown()
    {
        tracing::error!(error = ?e, "Failed to shutdown tracer provider");
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Once;

    use super::*;

    fn install_propagator() {
        static INIT: Once = Once::new();
        INIT.call_once(|| {
            #[allow(deprecated)]
            global::set_text_map_propagator(TextMapCompositePropagator::new(vec![
                Box::new(TraceContextPropagator::new()),
                Box::new(B3Propagator::new()),
            ]));
        });
    }

    #[test]
    fn extracts_w3c_trace_context() {
        install_propagator();
        let mut headers = HeaderMap::new();
        headers.insert(
            "traceparent",
            "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"
                .parse()
                .expect("valid header value"),
        );

        let context = extract_remote_context(&headers);
        let span = context.span();
        let span_context = span.span_context();
        assert!(span_context.is_valid());
        assert_eq!(
            span_context.trace_id().to_string(),
            "0af7651916cd43dd8448eb211c80319c"
        );
    }

    #[test]
    fn extracts_b3_trace_context() {
        install_propagator();
        let mut headers = HeaderMap::new();
        headers.insert(
            "x-b3-traceid",
            "463ac35c9f6413ad48485a3953bb6124"
                .parse()
                .expect("valid header value"),
        );
        headers.insert(
            "x-b3-spanid",
            "a2fb4a1d1a96d312".parse().expect("valid header value"),
        );
        headers.insert("x-b3-sampled", "1".parse().expect("valid header value"));

        let context = extract_remote_context(&headers);
        let span = context.span();
        let span_context = span.span_context();
        assert!(span_context.is_valid());
        assert_eq!(
            span_context.trace_id().to_string(),
            "463ac35c9f6413ad48485a3953bb6124"
        );
    }

    #[test]
    fn missing_headers_produce_invalid_context() {
        install_propagator();
        let context = extract_remote_context(&HeaderMap::new());
        assert!(!context.span().span_context().is_valid());
    }

    #[test]
    fn injects_trace_ids_into_json_line() {
        let with_ids = inject_trace_ids(
            "{\"message\":\"hello\"}\n",
            "0af7651916cd43dd8448eb211c80319c",
            "b7ad6b7169203331",
        );
        assert_eq!(
            with_ids,
            "{\"message\":\"hello\",\"trace_id\":\"0af7651916cd43dd8448eb211c80319c\",\"span_id\":\"b7ad6b7169203331\"}"
        );
    }

    #[test]
    fn parse_sampler_accepts_documented_values() {
        assert!(matches!(
            parse_sampler("always").expect("always"),
            Sampler::AlwaysOn
        ));
        assert!(matches!(
            parse_sampler("never").expect("never"),
            Sampler::AlwaysOff
        ));
        assert!(matches!(
            parse_sampler("parentbased_always_on").expect("parentbased"),
            Sampler::ParentBased(_)
        ));
        assert!(matches!(
            parse_sampler("ratio:0.25").expect("ratio"),
            Sampler::ParentBased(_)
        ));
        assert!(parse_sampler("ratio:2.0").is_err());
        assert!(parse_sampler("sometimes").is_err());
    }
}
