use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use {{ crate_name }}::config::DataflowConfig;
use {{ crate_name }}::routes;
use {{ crate_name }}::state::AppState;
use {{ crate_name }}::worker::{WorkerController, describe_metrics};
use tokio::signal;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let core_config = service_core::config::Config::load().map_err(|err| {
        eprintln!("Configuration error: {err}");
        err
    })?;
    let config = DataflowConfig::load().map_err(|err| {
        eprintln!("Dataflow configuration error: {err}");
        err
    })?;

    let runtime = service_core::bootstrap::initialize(&core_config, env!("CARGO_PKG_NAME"), None).await?;
    describe_metrics();

{% if lakehouse %}
    let lakehouse = if config.lakehouse.rest_uri.trim().is_empty() {
        tracing::info!("Lakehouse disabled (no Iceberg REST catalog configured)");
        None
    } else {
        Some(Arc::new(
            {{ crate_name }}::lakehouse::Lakehouse::init(&config.lakehouse).await?,
        ))
    };
{% endif %}

    let shutdown_timeout = Duration::from_millis(config.timely.shutdown_timeout_ms);
    let controller = WorkerController::spawn(config.timely.clone())?;
    let worker = controller.handle();

    let ingestion_ready = Arc::new(AtomicBool::new({% if kafka_source %}true{% else %}false{% endif %}));
    let (shutdown_tx, shutdown_rx) = tokio::sync::watch::channel(false);
{% if ingestion_direct %}
    let consumer_task = tokio::spawn({{ crate_name }}::consumer::run_logged(
        config.kafka.clone(),
        worker.clone(),
        Arc::clone(&ingestion_ready),
        shutdown_rx,
    ));
{% else %}
    let _ = shutdown_rx;
{% endif %}

    let state = AppState {
        core: runtime.state.clone(),
        worker,
        config: Arc::new(config),
        ingestion_ready,
{% if lakehouse %}
        lakehouse,
{% endif %}
    };
    let app = routes::create_router(state);

    let addr = format!("{}:{}", core_config.server.host, core_config.server.port);
    let listener = tokio::net::TcpListener::bind(&addr).await?;
    tracing::info!(address = %addr, "Dataflow service listening");

    let signal_tx = shutdown_tx.clone();
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<std::net::SocketAddr>(),
    )
    .with_graceful_shutdown(async move {
        shutdown_signal().await;
        let _ = signal_tx.send(true);
    })
    .await?;

    // Stop intake first, then drain the Timely worker group, then the core
    // runtime (PostgreSQL/telemetry).
    let _ = shutdown_tx.send(true);
{% if ingestion_direct %}
    let _ = consumer_task.await;
{% endif %}
    controller.shutdown(shutdown_timeout);
    tracing::info!("Server shutting down");
    runtime.shutdown().await;

    Ok(())
}


/// Wait for SIGTERM or SIGINT.
async fn shutdown_signal() {
    let ctrl_c = async {
        signal::ctrl_c()
            .await
            .expect("Failed to install Ctrl+C handler");
    };

    #[cfg(unix)]
    let terminate = async {
        signal::unix::signal(signal::unix::SignalKind::terminate())
            .expect("Failed to install SIGTERM handler")
            .recv()
            .await;
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => tracing::info!("Received Ctrl+C signal"),
        _ = terminate => tracing::info!("Received SIGTERM signal"),
    }
}
