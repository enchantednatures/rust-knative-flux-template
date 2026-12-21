use {{ crate_name }}::lakehouse::validate_read_only_sql;

#[test]
fn query_guard_allows_reads_and_rejects_writes() {
    assert!(validate_read_only_sql("SELECT 1").is_ok());
    assert!(validate_read_only_sql("EXPLAIN SELECT 1").is_ok());
    assert!(validate_read_only_sql("SHOW TABLES").is_ok());
    assert!(validate_read_only_sql("DROP TABLE t").is_err());
    assert!(validate_read_only_sql("CREATE EXTERNAL TABLE t STORED AS CSV LOCATION 's3://x'").is_err());
    assert!(validate_read_only_sql("SELECT 1; DELETE FROM t").is_err());
}
