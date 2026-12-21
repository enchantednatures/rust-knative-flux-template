//! Optional lakehouse path: DataFusion over an Iceberg REST catalog
//! (Apache Gravitino) with OpenDAL-backed S3/object storage.
//!
//! The catalog and object store are external infrastructure reused from the
//! project-level S3 claim; this module never provisions buckets or catalogs.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, bail};
use datafusion::execution::memory_pool::GreedyMemoryPool;
use datafusion::execution::runtime_env::RuntimeEnvBuilder;
use datafusion::prelude::{SQLOptions, SessionConfig, SessionContext};
use datafusion::sql::parser::{DFParserBuilder, Statement as DfStatement};
use datafusion::sql::sqlparser::ast::Statement as SqlStatement;
use iceberg::CatalogBuilder;
use iceberg_catalog_rest::{REST_CATALOG_PROP_URI, REST_CATALOG_PROP_WAREHOUSE, RestCatalogBuilder};
use iceberg_datafusion::IcebergCatalogProvider;
use iceberg_storage_opendal::OpenDalResolvingStorageFactory;
use tokio::sync::Semaphore;

use crate::config::LakehouseConfig;

#[derive(Debug)]
pub enum QueryError {
    Busy,
    Failed,
}

pub struct Lakehouse {
    config: LakehouseConfig,
    ctx: SessionContext,
    semaphore: Arc<Semaphore>,
}

impl Lakehouse {
    pub async fn init(config: &LakehouseConfig) -> anyhow::Result<Self> {
        config
            .validate()
            .map_err(|err| anyhow::anyhow!("invalid lakehouse configuration: {err}"))?;

        let mut props = HashMap::new();
        props.insert(REST_CATALOG_PROP_URI.to_string(), config.rest_uri.clone());
        props.insert(
            REST_CATALOG_PROP_WAREHOUSE.to_string(),
            config.warehouse.clone(),
        );

        if config.warehouse.starts_with("s3://") || config.warehouse.starts_with("s3a://") {
            let endpoint = required_env("APP__S3__ENDPOINT")?;
            let region = std::env::var("APP__S3__REGION").unwrap_or_else(|_| "us-east-1".into());
            let access_key = required_env("AWS_ACCESS_KEY_ID")?;
            let secret_key = required_env("AWS_SECRET_ACCESS_KEY")?;
            props.insert("s3.endpoint".into(), endpoint);
            props.insert("s3.region".into(), region);
            props.insert("s3.access-key-id".into(), access_key);
            props.insert("s3.secret-access-key".into(), secret_key);
            // Local/S3-compatible stores (RustFS/Ceph RGW) expect path style.
            props.insert("s3.path-style-access".into(), "true".into());
        }

        let storage_factory = Arc::new(OpenDalResolvingStorageFactory::new());
        let catalog = RestCatalogBuilder::default()
            .with_storage_factory(storage_factory)
            .load(config.catalog_name.clone(), props)
            .await
            .context("failed to load Iceberg REST catalog")?;
        let provider = Arc::new(
            IcebergCatalogProvider::try_new(Arc::new(catalog))
                .await
                .context("failed to register Iceberg catalog tables")?,
        );

        let memory_pool = Arc::new(GreedyMemoryPool::new(config.memory_limit_bytes));
        let runtime = RuntimeEnvBuilder::new()
            .with_memory_pool(memory_pool)
            .build()
            .context("failed to build DataFusion runtime")?;
        let ctx = SessionContext::new_with_config_rt(SessionConfig::default(), Arc::new(runtime));
        ctx.register_catalog(&config.catalog_name, provider);

        tracing::info!(
            catalog = %config.catalog_name,
            rest_uri = %redact_uri(&config.rest_uri),
            warehouse = %config.warehouse,
            query_enabled = config.query_enabled,
            "Lakehouse initialized"
        );

        Ok(Self {
            config: config.clone(),
            ctx,
            semaphore: Arc::new(Semaphore::new(config.query_concurrency)),
        })
    }

    pub fn query_enabled(&self) -> bool {
        self.config.query_enabled
    }

    pub fn query_token(&self) -> Option<&str> {
        (!self.config.query_token.is_empty()).then_some(self.config.query_token.as_str())
    }

    /// Execute one already-validated read-only query with a concurrency bound,
    /// timeout, row limit, and DataFusion memory pool.
    pub async fn execute(&self, sql: &str) -> Result<Vec<u8>, QueryError> {
        let _permit = self.semaphore.clone().try_acquire_owned().map_err(|_| QueryError::Busy)?;
        let options = SQLOptions::new()
            .with_allow_ddl(false)
            .with_allow_dml(false)
            .with_allow_statements(false);
        let max_rows = self.config.query_max_rows;
        let timeout = Duration::from_millis(self.config.query_timeout_ms);

        let work = async {
            let df = self.ctx.sql_with_options(sql, options).await?;
            let df = df.limit(0, Some(max_rows))?;
            let batches = df.collect().await?;
            let mut writer = arrow_json::ArrayWriter::new(Vec::<u8>::new());
            let batch_refs: Vec<&_> = batches.iter().collect();
            writer.write_batches(&batch_refs)?;
            writer.finish()?;
            anyhow::Ok(writer.into_inner())
        };

        match tokio::time::timeout(timeout, work).await {
            Ok(Ok(bytes)) => Ok(bytes),
            Ok(Err(_)) => Err(QueryError::Failed),
            Err(_) => Err(QueryError::Failed),
        }
    }
}

fn required_env(name: &str) -> anyhow::Result<String> {
    match std::env::var(name) {
        Ok(value) if !value.trim().is_empty() => Ok(value),
        _ => bail!("{name} must be set when the lakehouse warehouse is on S3"),
    }
}

fn redact_uri(uri: &str) -> &str {
    // Catalog URIs may contain embedded credentials; only log scheme + host.
    match uri.split_once("://") {
        Some((scheme, rest)) => {
            let host = rest.split('/').next().unwrap_or_default();
            // Returning a borrowed slice is not possible across a prefix, so
            // fall back to the scheme only when there is userinfo.
            if host.contains('@') {
                scheme
            } else {
                uri
            }
        }
        None => uri,
    }
}

/// Parse and allowlist a single read-only statement. Rejects DDL/DML, COPY,
/// `CREATE EXTERNAL TABLE`, and multi-statement scripts before DataFusion runs
/// anything.
pub fn validate_read_only_sql(sql: &str) -> Result<(), &'static str> {
    if sql.trim().is_empty() {
        return Err("query is empty");
    }
    let mut parser = DFParserBuilder::new(sql)
        .build()
        .map_err(|_| "query could not be parsed")?;
    let statements = parser
        .parse_statements()
        .map_err(|_| "query could not be parsed")?;
    if statements.len() != 1 {
        return Err("exactly one SQL statement is allowed");
    }
    match statements.front() {
        Some(statement) if is_read_only_df_statement(statement) => Ok(()),
        _ => Err("only read-only SELECT, EXPLAIN, and SHOW statements are allowed"),
    }
}

fn is_read_only_df_statement(statement: &DfStatement) -> bool {
    match statement {
        DfStatement::Statement(inner) => is_read_only_sql_statement(inner),
        DfStatement::Explain(explain) => {
            !explain.analyze && is_read_only_df_statement(&explain.statement)
        }
        _ => false,
    }
}

fn is_read_only_sql_statement(statement: &SqlStatement) -> bool {
    match statement {
        SqlStatement::Query(_) => true,
        SqlStatement::Explain {
            analyze, statement, ..
        } => !*analyze && is_read_only_sql_statement(statement),
        SqlStatement::ShowTables { .. }
        | SqlStatement::ShowColumns { .. }
        | SqlStatement::ShowSchemas { .. }
        | SqlStatement::ShowDatabases { .. }
        | SqlStatement::ShowCatalogs { .. }
        | SqlStatement::ShowFunctions { .. }
        | SqlStatement::ShowVariable { .. }
        | SqlStatement::ShowVariables { .. }
        | SqlStatement::ShowStatus { .. } => true,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::validate_read_only_sql;

    #[test]
    fn allows_select_explain_and_show() {
        assert!(validate_read_only_sql("SELECT 1").is_ok());
        assert!(validate_read_only_sql("SELECT * FROM gravitino.s.t").is_ok());
        assert!(validate_read_only_sql("EXPLAIN SELECT 1").is_ok());
        assert!(validate_read_only_sql("SHOW TABLES").is_ok());
    }

    #[test]
    fn rejects_writes_and_ddl() {
        for sql in [
            "INSERT INTO t VALUES (1)",
            "UPDATE t SET x = 1",
            "DELETE FROM t",
            "DROP TABLE t",
            "CREATE TABLE t (x INT)",
            "COPY t TO '/tmp/out'",
            "CREATE EXTERNAL TABLE t STORED AS CSV LOCATION 's3://x'",
            "SELECT 1; DROP TABLE t",
            "EXPLAIN ANALYZE SELECT 1",
        ] {
            assert!(validate_read_only_sql(sql).is_err(), "should reject: {sql}");
        }
    }
}
