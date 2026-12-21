//! Bounded ingress queue and Timely Dataflow worker lifecycle.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use crossbeam_channel::{Receiver, Sender, TrySendError};
use metrics::{counter, gauge, histogram};
use tokio::sync::oneshot;
use tracing::instrument;

use crate::config::TimelyConfig;
use crate::events::DecodedEvent;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProcessedEvent {
    pub id: String,
    pub event_type: String,
    pub key: Option<String>,
    pub event_time_ms: i64,
    pub payload_bytes: usize,
}

/// Deterministic map/filter step run inside the Timely dataflow.
pub fn transform_event(decoded: &DecodedEvent) -> Option<ProcessedEvent> {
    let event = &decoded.event;
    if event.id.trim().is_empty() {
        return None;
    }
    Some(ProcessedEvent {
        id: event.id.clone(),
        event_type: event.event_type.clone(),
        key: decoded.key.clone(),
        event_time_ms: decoded.event_time_ms,
        payload_bytes: serde_json::to_vec(&event.payload)
            .map(|bytes| bytes.len())
            .unwrap_or(0),
    })
}

pub fn describe_metrics() {
    metrics::describe_counter!(
        "dataflow_events_received_total",
        "Events accepted into the bounded ingress queue"
    );
    metrics::describe_counter!(
        "dataflow_events_processed_total",
        "Events mapped by the Timely dataflow"
    );
    metrics::describe_counter!(
        "dataflow_ingress_rejected_total",
        "HTTP ingress rejections by reason (full or closed)"
    );
    metrics::describe_counter!(
        "dataflow_decode_errors_total",
        "Kafka/CloudEvent payloads that failed validation or decoding"
    );
    metrics::describe_counter!(
        "dataflow_events_late_total",
        "Events whose event time was older than the lateness bound"
    );
    metrics::describe_gauge!(
        "dataflow_queue_depth",
        "Current number of queued events awaiting the Timely worker"
    );
    metrics::describe_histogram!(
        "dataflow_batch_size",
        "Number of events accepted into one micro-batch"
    );
    metrics::describe_histogram!(
        "dataflow_worker_step_duration_seconds",
        "Time spent processing one Timely micro-batch"
    );
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EnqueueError {
    Full,
    Closed,
}

impl EnqueueError {
    pub fn reason(self) -> &'static str {
        match self {
            Self::Full => "full",
            Self::Closed => "closed",
        }
    }
}

struct QueuedEvent {
    event: DecodedEvent,
    ack: Option<oneshot::Sender<()>>,
}

/// Cloneable producer handle handed to HTTP handlers and Kafka consumers.
#[derive(Clone)]
pub struct WorkerHandle {
    tx: Sender<QueuedEvent>,
    alive: Arc<AtomicBool>,
    shutting_down: Arc<AtomicBool>,
}

impl WorkerHandle {
    /// Non-blocking enqueue used by HTTP `POST /events`.
    pub fn try_enqueue(&self, event: DecodedEvent) -> Result<(), EnqueueError> {
        if self.shutting_down.load(Ordering::Acquire) || !self.alive.load(Ordering::Acquire) {
            counter!("dataflow_ingress_rejected_total", "reason" => "closed").increment(1);
            return Err(EnqueueError::Closed);
        }
        match self.tx.try_send(QueuedEvent { event, ack: None }) {
            Ok(()) => {
                counter!("dataflow_events_received_total").increment(1);
                gauge!("dataflow_queue_depth").set(self.tx.len() as f64);
                Ok(())
            }
            Err(TrySendError::Full(_)) => {
                counter!("dataflow_ingress_rejected_total", "reason" => "full").increment(1);
                Err(EnqueueError::Full)
            }
            Err(TrySendError::Disconnected(_)) => {
                counter!("dataflow_ingress_rejected_total", "reason" => "closed").increment(1);
                Err(EnqueueError::Closed)
            }
        }
    }

    /// Bounded, awaiting enqueue used by the Kafka consumer for backpressure.
    /// Returns a oneshot receiver that resolves after the micro-batch has been
    /// stepped through the dataflow when the sender commits offsets.
    pub async fn enqueue_blocking(
        &self,
        event: DecodedEvent,
    ) -> Result<oneshot::Receiver<()>, EnqueueError> {
        loop {
            if self.shutting_down.load(Ordering::Acquire) || !self.alive.load(Ordering::Acquire) {
                return Err(EnqueueError::Closed);
            }
            let (ack_tx, ack_rx) = oneshot::channel();
            match self.tx.try_send(QueuedEvent {
                event: event.clone(),
                ack: Some(ack_tx),
            }) {
                Ok(()) => {
                    counter!("dataflow_events_received_total").increment(1);
                    gauge!("dataflow_queue_depth").set(self.tx.len() as f64);
                    return Ok(ack_rx);
                }
                Err(TrySendError::Full(_)) => {
                    // Pause intake so lag accumulates in Kafka instead of memory.
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
                Err(TrySendError::Disconnected(_)) => return Err(EnqueueError::Closed),
            }
        }
    }

    pub fn is_alive(&self) -> bool {
        self.alive.load(Ordering::Acquire) && !self.shutting_down.load(Ordering::Acquire)
    }

    pub fn queue_depth(&self) -> usize {
        self.tx.len()
    }
}

struct AliveGuard(Arc<AtomicBool>);
impl Drop for AliveGuard {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

pub struct WorkerController {
    handle: WorkerHandle,
    join: Option<std::thread::JoinHandle<()>>,
    done_rx: Receiver<()>,
}

impl WorkerController {
    pub fn spawn(config: TimelyConfig) -> anyhow::Result<Self> {
        let (tx, rx) = crossbeam_channel::bounded(config.queue_capacity);
        let alive = Arc::new(AtomicBool::new(true));
        let shutting_down = Arc::new(AtomicBool::new(false));
        let (done_tx, done_rx) = crossbeam_channel::bounded(1);

        let handle = WorkerHandle {
            tx,
            alive: Arc::clone(&alive),
            shutting_down: Arc::clone(&shutting_down),
        };

        let thread_alive = Arc::clone(&alive);
        let thread_shutdown = Arc::clone(&shutting_down);
        let join = std::thread::Builder::new()
            .name("timely-coordinator".into())
            .spawn(move || {
                let _guard = AliveGuard(thread_alive);
                if let Err(err) = run_timely_worker(config, rx, thread_shutdown) {
                    tracing::error!(error = %err, "Timely worker group exited with an error");
                }
                let _ = done_tx.send(());
            })?;

        Ok(Self {
            handle,
            join: Some(join),
            done_rx,
        })
    }

    pub fn handle(&self) -> WorkerHandle {
        self.handle.clone()
    }

    /// Stop intake, let the worker drain queued events, and join within the
    /// configured termination budget.
    pub fn shutdown(mut self, timeout: Duration) {
        self.handle
            .shutting_down
            .store(true, Ordering::Release);
        match self.done_rx.recv_timeout(timeout) {
            Ok(()) | Err(crossbeam_channel::RecvTimeoutError::Disconnected) => {}
            Err(crossbeam_channel::RecvTimeoutError::Timeout) => {
                tracing::warn!(
                    timeout_ms = timeout.as_millis() as u64,
                    "Timely worker did not drain before shutdown timeout"
                );
                self.handle.alive.store(false, Ordering::Release);
            }
        }
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

#[instrument(
    name = "dataflow.worker_group",
    skip(config, rx, shutting_down),
    fields(worker_threads = config.worker_threads, queue_capacity = config.queue_capacity)
)]
fn run_timely_worker(
    config: TimelyConfig,
    rx: Receiver<QueuedEvent>,
    shutting_down: Arc<AtomicBool>,
) -> Result<(), String> {
    let idle_tick = Duration::from_millis(config.idle_tick_ms.max(10));
    let batch_size = config.batch_size;
    let lateness_ms = config.lateness_ms;

    let guards = timely::execute(timely::Config::process(config.worker_threads), move |worker| {
        let rx = rx.clone();
        let shutting_down = Arc::clone(&shutting_down);

        let (mut input, probe) = worker.dataflow::<u64, _, _>(|scope| {
            use timely::dataflow::operators::vec::{Filter, Map};
            use timely::dataflow::operators::{Inspect, Input, Probe};

            let (input, stream) = scope.new_input::<Vec<DecodedEvent>>();
            let stream = stream
                .map(|decoded| transform_event(&decoded))
                .filter(|processed| processed.is_some())
                .map(|processed| processed.expect("filtered Some"))
                .inspect(|processed: &ProcessedEvent| {
                    counter!("dataflow_events_processed_total").increment(1);
                    tracing::debug!(
                        event_id = %processed.id,
                        event_type = %processed.event_type,
                        event_time_ms = processed.event_time_ms,
                        payload_bytes = processed.payload_bytes,
                        "Processed dataflow event"
                    );
                });
            let (probe, _stream) = stream.probe();
            (input, probe)
        });

        let mut last_watermark: u64 = 0;
        loop {
            let mut batch: Vec<QueuedEvent> = Vec::new();
            match rx.recv_timeout(idle_tick) {
                Ok(first) => {
                    batch.push(first);
                    while batch.len() < batch_size {
                        match rx.try_recv() {
                            Ok(next) => batch.push(next),
                            Err(_) => break,
                        }
                    }
                }
                Err(crossbeam_channel::RecvTimeoutError::Timeout) => {}
                Err(crossbeam_channel::RecvTimeoutError::Disconnected) => break,
            }

            let shutdown_requested = shutting_down.load(Ordering::Acquire);
            if batch.is_empty() {
                // Idle tick: advance the watermark toward wall clock so any
                // windowed operators close without waiting for a new event.
                let now_ms = chrono::Utc::now().timestamp_millis().max(0) as u64;
                let target = now_ms.saturating_sub(lateness_ms).max(last_watermark);
                if target > last_watermark {
                    input.advance_to(target);
                    last_watermark = target;
                    input.flush();
                    worker.step_while(|| probe.less_than(input.time()));
                } else if shutdown_requested {
                    break;
                }
                if shutdown_requested && rx.is_empty() {
                    break;
                }
                continue;
            }

            let started = std::time::Instant::now();
            histogram!("dataflow_batch_size").record(batch.len() as f64);
            let mut acks = Vec::new();
            batch.sort_by_key(|queued| queued.event.event_time_ms);

            for queued in batch {
                let raw_time = queued.event.event_time_ms.max(0) as u64;
                let watermark_floor = last_watermark.saturating_sub(lateness_ms);
                if raw_time < watermark_floor {
                    counter!("dataflow_events_late_total").increment(1);
                }
                let timestamp = raw_time.max(last_watermark);
                if timestamp > last_watermark {
                    input.advance_to(timestamp);
                    last_watermark = timestamp;
                }
                input.send(queued.event);
                if let Some(ack) = queued.ack {
                    acks.push(ack);
                }
            }

            // Close this micro-batch's epoch by advancing one millisecond and
            // stepping until the probe catches up.
            input.flush();
            let closing = last_watermark.saturating_add(1);
            input.advance_to(closing);
            last_watermark = closing;
            worker.step_while(|| probe.less_than(input.time()));
            histogram!("dataflow_worker_step_duration_seconds")
                .record(started.elapsed().as_secs_f64());
            gauge!("dataflow_queue_depth").set(rx.len() as f64);

            // Offsets are only acknowledged after the micro-batch has been
            // stepped through the dataflow.
            for ack in acks {
                let _ = ack.send(());
            }

            if shutdown_requested && rx.is_empty() {
                break;
            }
        }
    })
    .map_err(|err| err.to_string())?;

    // Dropping WorkerGuards joins the timely worker threads.
    drop(guards);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::events::DecodedEvent;

    fn decoded(id: &str, happened_ms: i64) -> DecodedEvent {
        DecodedEvent {
            event: crate::events::{{ event_type }} {
                id: id.into(),
                event_type: "test".into(),
                occurred_at: None,
                payload: serde_json::json!({"n": 1}),
            },
            event_time_ms: happened_ms,
            key: Some("k".into()),
        }
    }

    #[test]
    fn transform_is_deterministic() {
        let input = decoded("a", 10);
        assert_eq!(transform_event(&input), transform_event(&input));
    }

    #[test]
    fn try_enqueue_reports_full_and_closed() {
        let (tx, rx) = crossbeam_channel::bounded(1);
        let handle = WorkerHandle {
            tx,
            alive: Arc::new(AtomicBool::new(true)),
            shutting_down: Arc::new(AtomicBool::new(false)),
        };
        assert!(handle.try_enqueue(decoded("1", 1)).is_ok());
        assert_eq!(handle.try_enqueue(decoded("2", 2)), Err(EnqueueError::Full));
        drop(rx);
        assert_eq!(
            handle.try_enqueue(decoded("3", 3)),
            Err(EnqueueError::Closed)
        );
    }

    #[test]
    fn worker_starts_and_shuts_down() {
        let config = TimelyConfig {
            worker_threads: 1,
            queue_capacity: 8,
            batch_size: 4,
            idle_tick_ms: 20,
            lateness_ms: 1000,
            shutdown_timeout_ms: 2000,
        };
        let controller = WorkerController::spawn(config).expect("spawn worker");
        let handle = controller.handle();
        assert!(handle.is_alive());
        assert!(handle.try_enqueue(decoded("evt-worker", 1)).is_ok());
        controller.shutdown(Duration::from_secs(2));
        assert!(!handle.is_alive());
    }
}
