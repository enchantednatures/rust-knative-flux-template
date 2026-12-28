use figment::{
    Figment,
    providers::{Env, Format, Serialized, Toml},
};
use serde::{Deserialize, Serialize};

#[cfg(feature = "s3")]
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct S3Config {
    /// S3-compatible endpoint (required for RustFS/S3-compatible storage)
    pub endpoint: String,
    /// Bucket name
    pub bucket: String,
    /// AWS region (use "us-east-1" for RustFS)
    pub region: String,
    // Credentials via AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY env vars
}

#[cfg(feature = "kafka")]
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct KafkaConfig {
    /// Kafka broker URL (e.g., "kafka.kafka.svc.cluster.local:9092")
    /// REQUIRED - must be provided via config file or APP__KAFKA__BROKER_URL
    pub broker_url: String,
    /// Kafka topic name for events
    /// REQUIRED - must be provided via config file or APP__KAFKA__TOPIC
    pub topic: String,
    /// CloudEvents event name/type (e.g., "com.example.service.event.published")
    /// REQUIRED - must be provided via config file or APP__KAFKA__EVENT_NAME
    pub event_name: String,
    /// Compression codec: "snappy", "gzip", "lz4", "zstd", or "none"
    #[serde(default = "default_compression")]
    pub compression: String,
    /// Linger time in milliseconds (batches messages up to this duration)
    #[serde(default = "default_linger_ms")]
    pub linger_ms: u32,
    /// Number of retries for failed sends
    #[serde(default = "default_retries")]
    pub retries: u32,
    /// Request timeout in milliseconds
    #[serde(default = "default_timeout_ms")]
    pub timeout_ms: u32,
}

#[cfg(feature = "kafka")]
fn default_compression() -> String {
    "snappy".into()
}

#[cfg(feature = "kafka")]
fn default_linger_ms() -> u32 {
    5
}

#[cfg(feature = "kafka")]
fn default_retries() -> u32 {
    3
}

#[cfg(feature = "kafka")]
fn default_timeout_ms() -> u32 {
    10000
}

#[cfg(feature = "postgres")]
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct PostgresConfig {
    /// libpq-style DSN. Injected at runtime via APP__POSTGRES__URL (defaults: empty string - set in k8s from CNPG secret)
    pub url: String,
    /// Optional host override applied to the parsed DSN: points the pool at
    /// a PgBouncer Pooler service (`APP__POSTGRES__HOST`) instead of the
    /// `<cluster>-rw` service baked into the CNPG-generated `uri` secret.
    #[serde(default)]
    pub host: Option<String>,
    /// Optional database-name override applied to the parsed DSN
    /// (`APP__POSTGRES__DATABASE`). Lets a service target its own database on
    /// the shared cluster while keeping the credentials/DSN from the
    /// `<cluster>-app` secret.
    #[serde(default)]
    pub database: Option<String>,
    /// ssl mode: "disable" | "require" | "verify-ca" | "verify-full"
    #[serde(default = "default_postgres_ssl_mode")]
    pub ssl_mode: String,
    /// Optional path to CA cert (CNPG server CA mounted secret). Empty when ssl_mode = disable/require
    #[serde(default)]
    pub ssl_root_cert_path: Option<String>,
    /// Run embedded sqlx migrations at startup
    #[serde(default = "default_true")]
    pub run_migrations: bool,
    #[serde(default = "default_postgres_max_connections")]
    pub max_connections: u32,
}

#[cfg(feature = "postgres")]
fn default_postgres_ssl_mode() -> String {
    "verify-full".into()
}

#[cfg(feature = "postgres")]
fn default_true() -> bool {
    true
}

#[cfg(feature = "postgres")]
fn default_postgres_max_connections() -> u32 {
    5
}

{% if feature_gravitino %}
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct LakehouseConfig {
    /// Iceberg REST catalog endpoint. In Kubernetes this is populated from the
    /// chart-created `<project>-gravitino-connection` ConfigMap (`uri` key)
    /// via APP__LAKEHOUSE__REST_URI; the endpoint path is `/iceberg`.
    pub rest_uri: String,
    /// Iceberg catalog name advertised by Gravitino (`catalog` key).
    pub catalog: String,
    /// S3 warehouse URI advertised by Gravitino (`warehouse` key).
    pub warehouse: String,
}
{% endif %}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct Config {
    pub server: ServerConfig,
    {% if feature_redis %}
    #[cfg(feature = "redis")]
    pub redis: RedisConfig,
    {% endif %}
    pub telemetry: TelemetryConfig,
    #[cfg(feature = "s3")]
    pub s3: S3Config,
    #[cfg(feature = "kafka")]
    pub kafka: Option<KafkaConfig>,
    #[cfg(feature = "postgres")]
    pub postgres: PostgresConfig,
    {% if feature_gravitino %}
    pub lakehouse: LakehouseConfig,
    {% endif %}
}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct ServerConfig {
    pub host: String,
    pub port: u16,
}

{% if feature_redis %}
#[cfg(feature = "redis")]
#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct RedisConfig {
    /// Redis connection URL
    /// Format: redis://[:password@]host[:port][/db]
    /// MUST be provided via config file or APP__REDIS__URL environment variable
    pub url: String,
}
{% endif %}

#[derive(Debug, Clone, Deserialize, Serialize)]
pub struct TelemetryConfig {
    /// OTLP endpoint for traces (optional)
    /// If not set, traces will only be logged
    pub otlp_endpoint: Option<String>,
    pub service_name: String,
    pub log_level: String,
    /// Trace sampler: `parentbased_always_on` (default), `parentbased_always_off`,
    /// `always_on`, `always_off`, or `ratio:<0.0-1.0>`.
    #[serde(default = "default_sampler")]
    pub sampler: String,
}

fn default_sampler() -> String {
    "parentbased_always_on".into()
}

impl Default for Config {
    fn default() -> Self {
        Self {
            server: ServerConfig {
                host: "0.0.0.0".into(),
                port: 8080,
            },
            {% if feature_redis %}
            #[cfg(feature = "redis")]
            redis: RedisConfig {
                url: "redis://localhost:6379".into(),
            },
            {% endif %}
            telemetry: TelemetryConfig {
                otlp_endpoint: None,
                service_name: "service".into(),
                log_level: "info".into(),
                sampler: default_sampler(),
            },
            #[cfg(feature = "s3")]
            s3: S3Config {
                endpoint: "http://localhost:9000".into(),
                bucket: "data".into(),
                region: "us-east-1".into(),
            },
            #[cfg(feature = "kafka")]
            kafka: None,
            #[cfg(feature = "postgres")]
            postgres: PostgresConfig {
                url: String::new(),
                host: None,
                database: None,
                ssl_mode: default_postgres_ssl_mode(),
                ssl_root_cert_path: None,
                run_migrations: true,
                max_connections: default_postgres_max_connections(),
            },
            {% if feature_gravitino %}
            lakehouse: LakehouseConfig {
                rest_uri: "http://localhost:9001/iceberg".into(),
                catalog: "{{ gravitino_catalog_name }}".into(),
                warehouse: "s3://{{ project_name | replace: '_', '-' }}-app-data/{{ gravitino_warehouse_path }}".into(),
            },
            {% endif %}
        }
    }
}

impl Config {
    /// Load configuration with the following priority (highest to lowest):
    /// 1. Environment variables (APP__* prefix)
    /// 2. Environment-specific config file (config/{env}.toml)
    /// 3. Default values
    ///
    /// # Example Environment Variables
    /// - APP__SERVER__PORT=9000
    /// {% if feature_redis %}- APP__REDIS__URL=redis://:password@host:6379/0
    /// {% endif %}- APP__TELEMETRY__OTLP_ENDPOINT=http://otel-collector:4317
    /// - APP__KAFKA__BROKER_URL=kafka.kafka.svc.cluster.local:9092
    /// - APP__KAFKA__TOPIC=events
    /// - APP__KAFKA__EVENT_NAME=com.example.service.event.published
    /// - APP__POSTGRES__URL=postgres://user:password@host:5432/dbname
    /// - APP__POSTGRES__DATABASE=my_service{% if feature_gravitino %}
    /// - APP__LAKEHOUSE__REST_URI=http://<project>-gravitino.<ns>.svc.cluster.local:9001/iceberg
    /// - APP__LAKEHOUSE__CATALOG=lakehouse
    /// - APP__LAKEHOUSE__WAREHOUSE=s3://<bucket>/<path>{% endif %}
    #[allow(clippy::result_large_err)]
    pub fn load() -> Result<Self, figment::Error> {
        let env = std::env::var("APP_ENV").unwrap_or_else(|_| "development".into());

        let config: Config = Figment::new()
            // 1. Start with defaults
            .merge(Serialized::defaults(Config::default()))
            // 2. Merge the layered TOML files. No `.nested()`: with it, figment
            //    treats each top-level `[section]` table as an alternate
            //    PROFILE and drops the values entirely; without it the file's
            //    top-level tables map onto Config's fields directly.
            .merge(Toml::file("config/default.toml"))
            .merge(Toml::file(format!("config/{}.toml", env)))
            // 3. Override with environment variables (highest priority)
            // APP__SERVER__PORT=9000 -> server.port = 9000
            .merge(Env::prefixed("APP__").split("__"))
            .extract()?;

        // Early validation: ensure critical values are present
        config.validate()?;

        Ok(config)
    }

    /// Validate configuration
    /// Fails fast if required values are missing or invalid
    #[allow(clippy::result_large_err)]
    fn validate(&self) -> Result<(), figment::Error> {
        {% if feature_redis %}
        #[cfg(feature = "redis")]
        if self.redis.url.is_empty() {
            return Err(figment::Error::from(
                "redis.url must be set (via config file or APP__REDIS__URL)",
            ));
        }
        {% endif %}

        if self.server.port == 0 {
            return Err(figment::Error::from("server.port must be non-zero"));
        }

        #[cfg(feature = "s3")]
        {
            if self.s3.endpoint.is_empty() {
                return Err(figment::Error::from(
                    "s3.endpoint must be set (via config file or APP__S3__ENDPOINT)",
                ));
            }

            if self.s3.bucket.is_empty() {
                return Err(figment::Error::from(
                    "s3.bucket must be set (via config file or APP__S3__BUCKET)",
                ));
            }
        }

        #[cfg(feature = "kafka")]
        if let Some(kafka) = &self.kafka {
            kafka.validate()?;
        }

        #[cfg(feature = "postgres")]
        self.postgres.validate()?;

        Ok(())
    }
}

#[cfg(feature = "kafka")]
impl KafkaConfig {
    /// Validate Kafka configuration
    /// Ensures required fields are non-empty and optional fields are within valid ranges
    #[allow(clippy::result_large_err)]
    pub fn validate(&self) -> Result<(), figment::Error> {
        if self.broker_url.is_empty() {
            return Err(figment::Error::from(
                "kafka.broker_url must be set (via config file or APP__KAFKA__BROKER_URL)",
            ));
        }

        if self.topic.is_empty() {
            return Err(figment::Error::from(
                "kafka.topic must be set (via config file or APP__KAFKA__TOPIC)",
            ));
        }

        if self.event_name.is_empty() {
            return Err(figment::Error::from(
                "kafka.event_name must be set (via config file or APP__KAFKA__EVENT_NAME)",
            ));
        }

        // Validate compression codec
        match self.compression.as_str() {
            "snappy" | "gzip" | "lz4" | "zstd" | "none" => {}
            _ => {
                return Err(figment::Error::from(
                    "kafka.compression must be one of: snappy, gzip, lz4, zstd, none",
                ));
            }
        }

        // Validate linger_ms range (0-60000 ms = 0-60 seconds)
        if self.linger_ms > 60000 {
            return Err(figment::Error::from("kafka.linger_ms must be <= 60000"));
        }

        // Validate timeout_ms range (1000-300000 ms = 1-300 seconds)
        if !(1000..=300000).contains(&self.timeout_ms) {
            return Err(figment::Error::from(
                "kafka.timeout_ms must be between 1000 and 300000",
            ));
        }

        // Validate event_name format (should match CloudEvents type field conventions)
        // Format: reverse-domain notation, alphanumeric and dots only
        if !self
            .event_name
            .chars()
            .all(|c| c.is_alphanumeric() || c == '.')
        {
            return Err(figment::Error::from(
                "kafka.event_name must contain only alphanumeric characters and dots (e.g., 'com.example.service.event')",
            ));
        }

        Ok(())
    }
}

#[cfg(feature = "postgres")]
impl PostgresConfig {
    /// Validate PostgreSQL configuration
    /// Ensures the DSN parses (when non-empty) and ssl_mode is a known value
    #[allow(clippy::result_large_err)]
    pub fn validate(&self) -> Result<(), figment::Error> {
        if !self.url.is_empty() {
            self.url
                .parse::<sqlx::postgres::PgConnectOptions>()
                .map_err(|e| {
                    figment::Error::from(format!("postgres.url is not a valid libpq DSN: {e}"))
                })?;
        }

        match self.ssl_mode.as_str() {
            "disable" | "require" | "verify-ca" | "verify-full" => {}
            _ => {
                return Err(figment::Error::from(
                    "postgres.ssl_mode must be one of: disable, require, verify-ca, verify-full",
                ));
            }
        }

        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    {% if feature_gravitino %}
    #[test]
    fn test_lakehouse_defaults() {
        let config = Config::default();
        assert_eq!(config.lakehouse.catalog, "{{ gravitino_catalog_name }}");
        assert!(config.lakehouse.rest_uri.ends_with("/iceberg"));
    }

    #[test]
    #[allow(clippy::result_large_err)]
    fn test_lakehouse_config_env_mapping() {
        figment::Jail::expect_with(|jail| {
            jail.set_env(
                "APP__LAKEHOUSE__REST_URI",
                "http://gravitino.default.svc:9001/iceberg",
            );
            jail.set_env("APP__LAKEHOUSE__CATALOG", "other_catalog");
            jail.set_env("APP__LAKEHOUSE__WAREHOUSE", "s3://bucket/prefix");

            let config: Config = Figment::new()
                .merge(Serialized::defaults(Config::default()))
                .merge(Env::prefixed("APP__").split("__"))
                .extract()?;

            assert_eq!(
                config.lakehouse.rest_uri,
                "http://gravitino.default.svc:9001/iceberg"
            );
            assert_eq!(config.lakehouse.catalog, "other_catalog");
            assert_eq!(config.lakehouse.warehouse, "s3://bucket/prefix");
            Ok(())
        });
    }

    {% endif %}
    #[test]
    fn test_default_config() {
        let config = Config::default();
        assert_eq!(config.server.port, 8080);
        assert_eq!(config.server.host, "0.0.0.0");
    }

    {% if feature_redis %}
    #[cfg(feature = "redis")]
    #[test]
    fn test_validation_fails_on_empty_redis_url() {
        let mut config = Config::default();
        config.redis.url = String::new();
        assert!(config.validate().is_err());
    }
    {% endif %}

    #[cfg(feature = "postgres")]
    #[test]
    #[allow(clippy::result_large_err)]
    fn test_toml_layering_loads_postgres_defaults() {
        // Asserts the loader actually merges the env-specific file (the
        // figment .nested() regression dropped all TOML sections because
        // they were treated as figment profiles). No `Env` provider here, so
        // ambient/parallel-test env leakage can't affect the assertions.
        figment::Jail::expect_with(|jail| {
            jail.create_dir("config")?;
            jail.create_file(
                "config/default.toml",
                r#"
[postgres]
ssl_mode = "verify-full"
ssl_root_cert_path = "/etc/secrets/pg-ca/ca.crt"
run_migrations = true
max_connections = 5
"#,
            )?;
            jail.create_file(
                "config/development.toml",
                r#"
[postgres]
ssl_mode = "require"
"#,
            )?;

            let cfg: Config = Figment::new()
                .merge(Serialized::defaults(Config::default()))
                .merge(Toml::file("config/default.toml"))
                .merge(Toml::file("config/development.toml"))
                .extract()
                .expect("layered config should load cleanly");

            assert_eq!(cfg.postgres.ssl_mode, "require");
            assert_eq!(
                cfg.postgres.ssl_root_cert_path.as_deref(),
                Some("/etc/secrets/pg-ca/ca.crt")
            );
            assert!(cfg.postgres.run_migrations);
            assert_eq!(cfg.postgres.max_connections, 5);
            Ok(())
        });
    }

    #[cfg(feature = "postgres")]
    #[test]
    #[allow(clippy::result_large_err)]
    fn test_postgres_config_env_mapping() {
        figment::Jail::expect_with(|jail| {
            jail.set_env(
                "APP__POSTGRES__URL",
                "postgres://user:secret@localhost:5432/testdb",
            );
            jail.set_env("APP__POSTGRES__DATABASE", "service_db");
            jail.set_env("APP__POSTGRES__SSL_MODE", "require");
            jail.set_env("APP__POSTGRES__SSL_ROOT_CERT_PATH", "/tmp/ca.crt");
            jail.set_env("APP__POSTGRES__RUN_MIGRATIONS", "false");
            jail.set_env("APP__POSTGRES__MAX_CONNECTIONS", "10");

            let config: Config = Figment::new()
                .merge(Serialized::defaults(Config::default()))
                .merge(Env::prefixed("APP__").split("__"))
                .extract()?;

            assert_eq!(
                config.postgres.url,
                "postgres://user:secret@localhost:5432/testdb"
            );
            assert_eq!(config.postgres.database.as_deref(), Some("service_db"));
            assert_eq!(config.postgres.ssl_mode, "require");
            assert_eq!(
                config.postgres.ssl_root_cert_path.as_deref(),
                Some("/tmp/ca.crt")
            );
            assert!(!config.postgres.run_migrations);
            assert_eq!(config.postgres.max_connections, 10);

            Ok(())
        });
    }

    #[cfg(feature = "postgres")]
    #[test]
    fn test_postgres_validation_allows_empty_url() {
        let config = Config::default();
        assert!(config.postgres.url.is_empty());
        assert!(config.validate().is_ok());
    }

    #[cfg(feature = "postgres")]
    #[test]
    fn test_postgres_validation_fails_on_invalid_url() {
        let mut config = Config::default();
        config.postgres.url = "not a valid dsn".into();
        assert!(config.validate().is_err());
    }

    #[cfg(feature = "postgres")]
    #[test]
    fn test_postgres_validation_fails_on_invalid_ssl_mode() {
        let mut config = Config::default();
        config.postgres.ssl_mode = "bogus".into();
        assert!(config.validate().is_err());
    }
}
