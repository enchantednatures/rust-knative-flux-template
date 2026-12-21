//! Shared application state for routing, readiness, and worker shutdown.

use std::sync::Arc;
use std::sync::atomic::AtomicBool;

use crate::config::DataflowConfig;
use crate::worker::WorkerHandle;
use service_core::state::AppState as CoreState;

#[derive(Clone)]
pub struct AppState {
    pub core: CoreState,
    pub worker: WorkerHandle,
    pub config: Arc<DataflowConfig>,
    /// Set when the direct Kafka consumer has subscribed (or true in source
    /// mode). Cleared when ingestion stops.
    pub ingestion_ready: Arc<AtomicBool>,
{% if lakehouse %}
    pub lakehouse: Option<Arc<crate::lakehouse::Lakehouse>>,
{% endif %}
}
