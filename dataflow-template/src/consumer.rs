//! Direct `rdkafka` consumer with manual commit after Timely processing.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use metrics::counter;
use rdkafka::ClientConfig;
use rdkafka::consumer::{CommitMode, Consumer, StreamConsumer};
use rdkafka::message::Message;
use tokio::sync::watch;
use tracing::{Instrument, instrument};

use crate::config::KafkaConsumerConfig;
use crate::events::decode_plain_json;
use crate::worker::WorkerHandle;

#[instrument(
    name = "dataflow.kafka_consumer",
    skip(config, worker, ingestion_ready),
    fields(topic = %config.topic, consumer_group = %config.consumer_group, broker = %config.broker_url)
)]
pub async fn run(
    config: KafkaConsumerConfig,
    worker: WorkerHandle,
    ingestion_ready: Arc<AtomicBool>,
    mut shutdown: watch::Receiver<bool>,
) -> anyhow::Result<()> {
    let consumer: StreamConsumer = ClientConfig::new()
        .set("bootstrap.servers", &config.broker_url)
        .set("group.id", &config.consumer_group)
        .set("enable.auto.commit", "false")
        .set("partition.assignment.strategy", "cooperative-sticky")
        .set("auto.offset.reset", &config.auto_offset_reset)
        .set("enable.partition.eof", "false")
        .set("session.timeout.ms", "10000")
        .set("max.poll.interval.ms", "300000")
        .create()
        .map_err(|err| anyhow::anyhow!("failed to create Kafka consumer: {err}"))?;

    consumer
        .subscribe(&[config.topic.as_str()])
        .map_err(|err| anyhow::anyhow!("failed to subscribe to Kafka topic: {err}"))?;

    // Subscription is active; /health/ready may now report ready.
    ingestion_ready.store(true, Ordering::Release);
    tracing::info!("Kafka consumer subscribed");

    loop {
        if *shutdown.borrow() {
            break;
        }
        let received = tokio::select! {
            _ = shutdown.changed() => {
                if *shutdown.borrow() {
                    break;
                }
                continue;
            }
            received = consumer.recv() => received,
        };

        let msg = match received {
            Ok(msg) => msg,
            Err(err) => {
                counter!("dataflow_kafka_receive_errors_total").increment(1);
                tracing::warn!(error = %err, "Kafka receive error");
                tokio::time::sleep(Duration::from_millis(100)).await;
                continue;
            }
        };

        let payload = msg.payload().unwrap_or(&[]);
        let fallback_ms = msg
            .timestamp()
            .to_millis()
            .unwrap_or_else(|| chrono::Utc::now().timestamp_millis());
        let decoded = decode_plain_json(payload, fallback_ms, msg.key());

        let event = match decoded {
            Ok(event) => event,
            Err(err) => {
                counter!("dataflow_decode_errors_total").increment(1);
                tracing::warn!(
                    partition = msg.partition(),
                    offset = msg.offset(),
                    key = ?msg.key(),
                    error = %err,
                    "Dropping undecodable Kafka record"
                );
                let _ = consumer.commit_message(&msg, CommitMode::Async);
                continue;
            }
        };

        match worker.enqueue_blocking(event).await {
            Ok(processed) => {
                // Commit only after the corresponding Timely micro-batch has
                // been stepped (at-least-once delivery).
                match tokio::time::timeout(Duration::from_secs(30), processed).await {
                    Ok(Ok(())) => {
                        let _ = consumer.commit_message(&msg, CommitMode::Async);
                    }
                    _ => {
                        tracing::warn!(
                            partition = msg.partition(),
                            offset = msg.offset(),
                            "Timely processing acknowledgement timed out; leaving offset uncommitted"
                        );
                    }
                }
            }
            Err(err) => {
                tracing::warn!(reason = err.reason(), "Ingress queue closed; stopping Kafka consumer");
                break;
            }
        }
    }

    ingestion_ready.store(false, Ordering::Release);
    tracing::info!(topic = %config.topic, "Kafka consumer stopped");
    Ok(())
}

/// Tokio task wrapper that logs failures.
pub async fn run_logged(
    config: KafkaConsumerConfig,
    worker: WorkerHandle,
    ingestion_ready: Arc<AtomicBool>,
    shutdown: watch::Receiver<bool>,
) {
    let span = tracing::info_span!("dataflow.kafka_task");
    if let Err(err) = run(config, worker, ingestion_ready.clone(), shutdown)
        .instrument(span)
        .await
    {
        ingestion_ready.store(false, Ordering::Release);
        tracing::error!(error = %err, "Kafka consumer task failed");
    }
}
