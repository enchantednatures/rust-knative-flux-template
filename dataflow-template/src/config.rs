//! Service-specific configuration layered over the shared `service-core`
//! configuration files and `APP__*` environment variables.

use figment::{
    Figment,
    providers::{Env, Format, Serialized, Toml},
};
use serde::{Deserialize, Serialize};

const DEFAULT_QUEUE_CAPACITY: usize = 1024;
const DEFAULT_BATCH_SIZE: usize = 64;
const DEFAULT_IDLE_TICK_MS: u64 = 1000;
const DEFAULT_LATENESS_MS: u64 = 60_000;
const DEFAULT_SHUTDOWN_TIMEOUT_MS: u64 = 10_000;

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct KafkaConsumerConfig {
    #[serde(default)]
    pub broker_url: String,
    #[serde(default)]
    pub topic: String,
    #[serde(default)]
    pub consumer_group: String,
    #[serde(default = "default_offset_reset")]
    pub auto_offset_reset: String,
}

fn default_offset_reset() -> String {
    "earliest".into()
}

impl Default for KafkaConsumerConfig {
    fn default() -> Self {
        Self {
            broker_url: String::new(),
            topic: String::new(),
            consumer_group: String::new(),
            auto_offset_reset: default_offset_reset(),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct TimelyConfig {
    #[serde(default = "default_workers")]
    pub worker_threads: usize,
    #[serde(default = "default_queue_capacity")]
    pub queue_capacity: usize,
    #[serde(default = "default_batch_size")]
    pub batch_size: usize,
    #[serde(default = "default_idle_tick_ms")]
    pub idle_tick_ms: u64,
    #[serde(default = "default_lateness_ms")]
    pub lateness_ms: u64,
    #[serde(default = "default_shutdown_timeout_ms")]
    pub shutdown_timeout_ms: u64,
}

fn default_workers() -> usize {
    1
}
fn default_queue_capacity() -> usize {
    DEFAULT_QUEUE_CAPACITY
}
fn default_batch_size() -> usize {
    DEFAULT_BATCH_SIZE
}
fn default_idle_tick_ms() -> u64 {
    DEFAULT_IDLE_TICK_MS
}
fn default_lateness_ms() -> u64 {
    DEFAULT_LATENESS_MS
}
fn default_shutdown_timeout_ms() -> u64 {
    DEFAULT_SHUTDOWN_TIMEOUT_MS
}

impl Default for TimelyConfig {
    fn default() -> Self {
        Self {
            worker_threads: default_workers(),
            queue_capacity: default_queue_capacity(),
            batch_size: default_batch_size(),
            idle_tick_ms: default_idle_tick_ms(),
            lateness_ms: default_lateness_ms(),
            shutdown_timeout_ms: default_shutdown_timeout_ms(),
        }
    }
}

{% if lakehouse %}
mod lakehouse_config {
    use super::*;

    #[derive(Debug, Clone, Deserialize, Serialize)]
    pub struct LakehouseConfig {
        #[serde(default)]
        pub rest_uri: String,
        #[serde(default)]
        pub warehouse: String,
        #[serde(default = "default_catalog_name")]
        pub catalog_name: String,
        #[serde(default)]
        pub query_enabled: bool,
        #[serde(default)]
        pub query_token: String,
        #[serde(default = "default_query_max_rows")]
        pub query_max_rows: usize,
        #[serde(default = "default_query_timeout_ms")]
        pub query_timeout_ms: u64,
        #[serde(default = "default_query_concurrency")]
        pub query_concurrency: usize,
        #[serde(default = "default_memory_limit_bytes")]
        pub memory_limit_bytes: usize,
    }

    fn default_catalog_name() -> String {
        "gravitino".into()
    }
    fn default_query_max_rows() -> usize {
        1000
    }
    fn default_query_timeout_ms() -> u64 {
        10_000
    }
    fn default_query_concurrency() -> usize {
        2
    }
    fn default_memory_limit_bytes() -> usize {
        256 * 1024 * 1024
    }

    impl Default for LakehouseConfig {
        fn default() -> Self {
            Self {
                rest_uri: String::new(),
                warehouse: String::new(),
                catalog_name: default_catalog_name(),
                query_enabled: false,
                query_token: String::new(),
                query_max_rows: default_query_max_rows(),
                query_timeout_ms: default_query_timeout_ms(),
                query_concurrency: default_query_concurrency(),
                memory_limit_bytes: default_memory_limit_bytes(),
            }
        }
    }

    impl LakehouseConfig {
        #[allow(clippy::result_large_err)]
        pub fn validate(&self) -> Result<(), figment::Error> {
            if self.rest_uri.trim().is_empty() {
                return Err(figment::Error::from(
                    "lakehouse.rest_uri must be set (APP__LAKEHOUSE__REST_URI)",
                ));
            }
            if !(self.rest_uri.starts_with("http://") || self.rest_uri.starts_with("https://")) {
                return Err(figment::Error::from(
                    "lakehouse.rest_uri must be an http:// or https:// URL",
                ));
            }
            if self.warehouse.trim().is_empty() {
                return Err(figment::Error::from(
                    "lakehouse.warehouse must be set (APP__LAKEHOUSE__WAREHOUSE)",
                ));
            }
            if self.catalog_name.trim().is_empty() {
                return Err(figment::Error::from("lakehouse.catalog_name must not be empty"));
            }
            if self.query_max_rows == 0 || self.query_max_rows > 100_000 {
                return Err(figment::Error::from(
                    "lakehouse.query_max_rows must be between 1 and 100000",
                ));
            }
            if !(100..=300_000).contains(&self.query_timeout_ms) {
                return Err(figment::Error::from(
                    "lakehouse.query_timeout_ms must be between 100 and 300000",
                ));
            }
            if self.query_concurrency == 0 || self.query_concurrency > 64 {
                return Err(figment::Error::from(
                    "lakehouse.query_concurrency must be between 1 and 64",
                ));
            }
            if self.memory_limit_bytes < 1024 * 1024 {
                return Err(figment::Error::from(
                    "lakehouse.memory_limit_bytes must be at least 1 MiB",
                ));
            }
            Ok(())
        }
    }
}

pub use lakehouse_config::LakehouseConfig;
{% endif %}

#[derive(Debug, Clone, Deserialize, Serialize, Default)]
pub struct DataflowConfig {
    #[serde(default)]
    pub kafka: KafkaConsumerConfig,
    #[serde(default)]
    pub timely: TimelyConfig,
{% if lakehouse %}
    #[serde(default)]
    pub lakehouse: LakehouseConfig,
{% endif %}
}

impl DataflowConfig {
    /// Load defaults, environment TOML, and `APP__*` environment overrides.
    #[allow(clippy::result_large_err)]
    pub fn load() -> Result<Self, figment::Error> {
        let env = std::env::var("APP_ENV").unwrap_or_else(|_| "development".into());

        let config: DataflowConfig = Figment::new()
            .merge(Serialized::defaults(DataflowConfig::default()))
            .merge(Toml::file("config/default.toml"))
            .merge(Toml::file(format!("config/{}.toml", env)))
            .merge(Env::prefixed("APP__").split("__"))
            .extract()?;

        config.validate()?;
        Ok(config)
    }

    #[allow(clippy::result_large_err)]
    pub fn validate(&self) -> Result<(), figment::Error> {
        if self.kafka.broker_url.trim().is_empty() {
            return Err(figment::Error::from(
                "kafka.broker_url must be set (APP__KAFKA__BROKER_URL)",
            ));
        }
        if self.kafka.topic.trim().is_empty() {
            return Err(figment::Error::from(
                "kafka.topic must be set (APP__KAFKA__TOPIC)",
            ));
        }
        if self.kafka.consumer_group.trim().is_empty() {
            return Err(figment::Error::from(
                "kafka.consumer_group must be set (APP__KAFKA__CONSUMER_GROUP)",
            ));
        }
        match self.kafka.auto_offset_reset.as_str() {
            "earliest" | "latest" => {}
            _ => {
                return Err(figment::Error::from(
                    "kafka.auto_offset_reset must be 'earliest' or 'latest'",
                ));
            }
        }

        if self.timely.worker_threads == 0 || self.timely.worker_threads > 128 {
            return Err(figment::Error::from(
                "timely.worker_threads must be between 1 and 128",
            ));
        }
        if self.timely.queue_capacity == 0 {
            return Err(figment::Error::from(
                "timely.queue_capacity must be greater than zero",
            ));
        }
        if self.timely.batch_size == 0 {
            return Err(figment::Error::from(
                "timely.batch_size must be greater than zero",
            ));
        }
        if self.timely.idle_tick_ms == 0 {
            return Err(figment::Error::from(
                "timely.idle_tick_ms must be greater than zero",
            ));
        }
        if self.timely.shutdown_timeout_ms == 0 {
            return Err(figment::Error::from(
                "timely.shutdown_timeout_ms must be greater than zero",
            ));
        }

{% if lakehouse %}
        self.lakehouse.validate()?;
{% endif %}

        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn valid_base() -> DataflowConfig {
        let mut config = DataflowConfig::default();
        config.kafka.broker_url = "kafka:9092".into();
        config.kafka.topic = "events".into();
        config.kafka.consumer_group = "group".into();
{% if lakehouse %}
        config.lakehouse.rest_uri = "http://gravitino:9001/iceberg/".into();
        config.lakehouse.warehouse = "s3://bucket/warehouse".into();
{% endif %}
        config
    }

    #[test]
    fn valid_config_passes() {
        assert!(valid_base().validate().is_ok());
    }

    #[test]
    fn rejects_empty_topic_or_group() {
        let mut config = valid_base();
        config.kafka.topic.clear();
        assert!(config.validate().is_err());

        let mut config = valid_base();
        config.kafka.consumer_group.clear();
        assert!(config.validate().is_err());
    }

    #[test]
    fn rejects_zero_queue_capacity() {
        let mut config = valid_base();
        config.timely.queue_capacity = 0;
        assert!(config.validate().is_err());
    }

{% if lakehouse %}
    #[test]
    fn lakehouse_validation_requires_uri_and_warehouse() {
        let mut config = valid_base();
        config.lakehouse.rest_uri.clear();
        config.lakehouse.warehouse.clear();
        assert!(config.validate().is_err());
        config.lakehouse.rest_uri = "http://gravitino:9001/iceberg/".into();
        assert!(config.validate().is_err());
        config.lakehouse.warehouse = "s3://bucket/warehouse".into();
        assert!(config.validate().is_ok());
        config.lakehouse.rest_uri = "not-a-url".into();
        assert!(config.validate().is_err());
    }

    #[test]
    fn lakehouse_query_defaults_disabled() {
        let config = valid_base();
        assert!(!config.lakehouse.query_enabled);
    }
{% endif %}

    #[test]
    #[allow(clippy::result_large_err)]
    fn env_overrides_toml() {
        figment::Jail::expect_with(|jail| {
            jail.set_env("APP__KAFKA__TOPIC", "from-env");
            let config: DataflowConfig = Figment::new()
                .merge(Serialized::defaults(DataflowConfig::default()))
                .merge(Env::prefixed("APP__").split("__"))
                .extract()?;
            assert_eq!(config.kafka.topic, "from-env");
            Ok(())
        });
    }
}
