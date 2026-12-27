// Post-generation hook: format the generated project.
//
// Runs after template expansion while the output still lives in
// cargo-generate's working copy (cargo-generate >= 0.23.14). Every command is
// wrapped in try/catch: failures are printed as warnings but never abort
// generation.
//
// Linting is intentionally NOT run here: a cold `cargo clippy` inside the
// temporary working copy compiles the whole crate graph and can block
// generation for many minutes. CI enforces clippy explicitly afterwards.
//
// Commands require `cargo generate --allow-commands` — mandatory when
// combined with `--silent`, since silent mode cannot prompt for approval.

print("\n╔════════════════════════════════════════════════════════╗");
print("║          Project Generation Complete! ✓               ║");
print("╚════════════════════════════════════════════════════════╝\n");

print("Naming Convention Info:");
print("  ✓ Rust code uses underscores in crate names (Cargo.toml)");
print("  ✓ Kubernetes services use hyphens in resource names");
print("  ✓ Docker images use hyphens in tags");
print("  ✓ All names are automatically normalized during generation\n");

let warnings = 0;

// Step 1: Format all generated code (non-blocking)
print("🔧 Running cargo fmt...");
try {
    system::command("cargo", ["fmt", "--all"]);
} catch (err) {
    warnings += 1;
    print("⚠️  cargo fmt failed (non-blocking): " + err);
    print("    Fix later with: cargo fmt --all");
}

// Step 2: Remove build artifacts so they are not copied into the output.
// cargo-generate copies everything from its working copy into the final
// project directory.
try {
    file::delete("target");
} catch (err) {
    print("⚠️  Could not remove target/ (non-blocking): " + err);
}

if warnings > 0 {
    print("\n⚠️  Post-generation format finished with " + warnings + " warning(s).");
    print("    The project was generated successfully — apply the fixes above manually.");
} else {
    print("\n✅ Generated project is formatted.");
}

// ── Generation inputs snapshot ────────────────────────────────────────────
//
// Records every resolved placeholder in `.cargo-generate/values.toml` so the
// project can be re-rendered later (`make template-update`, three-way merged)
// without re-answering the prompts.
//
// Invariants enforced by `scripts/check-template-values.sh` (template CI):
//   * the placeholder list below matches cargo-generate.toml exactly, in order
//   * TEMPLATE_VALUES_VERSION matches `[template] version` in cargo-generate.toml
//
// The list is explicit because cargo-generate's Rhai API exposes lookups
// (`variable::get` / `variable::is_set`) but no enumeration.

const TEMPLATE_VALUES_VERSION = "1.4.0";
const TEMPLATE_VALUES_PATH = ".cargo-generate/values.toml";

// Escapes a value for a TOML basic string. This engine only ships Rhai's
// "basic string" package (no `String::replace`), hence the manual loop.
fn template_values_escape(value) {
    let out = "";
    let i = 0;
    while i < value.len() {
        let c = value.sub_string(i, 1);
        if c == "\\" {
            out += "\\\\";
        } else if c == "\"" {
            out += "\\\"";
        } else if c == "\n" {
            out += "\\n";
        } else if c == "\r" {
            out += "\\r";
        } else if c == "\t" {
            out += "\\t";
        } else {
            out += c;
        }
        i += 1;
    }
    out
}

// BEGIN TEMPLATE VALUES PLACEHOLDERS
const TEMPLATE_VALUES_PLACEHOLDERS = [
    "project_name",
    "project_author",
    "generation_profile",
    "template_repo_url",
    "template_ref",
    "workload_type",
    "env_local",
    "env_dev",
    "env_staging",
    "env_prod",
    "feature_redis",
    "feature_s3",
    "feature_gravitino",
    "feature_postgres",
    "feature_kafka",
    "feature_flagger",
    "feature_gha_runner",
    "feature_opencode_ci",
    "feature_cluster_smoke",
    "feature_grafana_dashboards",
    "feature_keda",
    "event_source_kafka",
    "feature_cron",
    "feature_kyverno_guardrails",
    "enable_image_updates",
    "target_namespace",
    "manage_namespace",
    "github_org",
    "github_repo",
    "default_branch",
    "image_registry",
    "git_auth_secret",
    "image_pull_secret",
    "use_default_scaling",
    "custom_domain",
    "network_policy_allow_all",
    "base_min_scale",
    "base_max_scale",
    "base_target",
    "base_cpu_request",
    "base_cpu_limit",
    "base_memory_request",
    "base_memory_limit",
    "dev_min_scale",
    "dev_max_scale",
    "dev_cpu_request",
    "dev_cpu_limit",
    "dev_memory_request",
    "dev_memory_limit",
    "staging_min_scale",
    "staging_max_scale",
    "staging_cpu_request",
    "staging_cpu_limit",
    "staging_memory_request",
    "staging_memory_limit",
    "prod_min_scale",
    "prod_max_scale",
    "prod_cpu_request",
    "prod_cpu_limit",
    "prod_memory_request",
    "prod_memory_limit",
    "workload_replicas",
    "workload_strategy_type",
    "workload_max_unavailable",
    "workload_max_surge",
    "workload_termination_grace_period_seconds",
    "workload_prestop_sleep_seconds",
    "workload_pdb_enabled",
    "workload_pdb_min_available",
    "workload_service_type",
    "workload_service_port",
    "workload_session_affinity",
    "ingress_enabled",
    "ingress_class_name",
    "ingress_host",
    "ingress_path",
    "ingress_path_type",
    "ingress_tls_enabled",
    "ingress_tls_secret_name",
    "workload_replicas_dev",
    "workload_replicas_staging",
    "workload_replicas_prod",
    "kafka_topic",
    "kafka_source_topic",
    "kafka_consumer_group",
    "kafka_managed_cluster",
    "kafka_managed_provider",
    "keda_min_scale",
    "keda_max_scale",
    "keda_lag_threshold",
    "kafka_bootstrap_servers_staging",
    "kafka_bootstrap_servers_prod",
    "kafka_storage_class",
    "kafka_cluster_auth_type",
    "kafka_cluster_tls_enabled",
    "kafka_cluster_topics_create",
    "kafka_broker_auth_secret_name",
    "kafka_redpanda_sasl_secret_ref",
    "feature_bucket_notifications",
    "bucket_notification_events",
    "bucket_notification_topic_prefix",
    "bucket_notification_mechanism",
    "bucket_notification_user_secret_name",
    "bucket_notification_user_secret_key",
    "bucket_notification_password_secret_name",
    "bucket_notification_password_secret_key",
    "bucket_notification_use_ssl",
    "bucket_notification_disable_verify_ssl",
    "ceph_object_store_name",
    "ceph_object_store_namespace",
    "bucket_notification_put_key_prefix",
    "bucket_notification_put_key_suffix",
    "bucket_notification_put_partitions",
    "bucket_notification_put_dlq",
    "bucket_notification_post_key_prefix",
    "bucket_notification_post_key_suffix",
    "bucket_notification_post_partitions",
    "bucket_notification_post_dlq",
    "bucket_notification_copy_key_prefix",
    "bucket_notification_copy_key_suffix",
    "bucket_notification_copy_partitions",
    "bucket_notification_copy_dlq",
    "bucket_notification_multipart_key_prefix",
    "bucket_notification_multipart_key_suffix",
    "bucket_notification_multipart_partitions",
    "bucket_notification_multipart_dlq",
    "bucket_notification_delete_key_prefix",
    "bucket_notification_delete_key_suffix",
    "bucket_notification_delete_partitions",
    "bucket_notification_delete_dlq",
    "bucket_notification_delete_marker_key_prefix",
    "bucket_notification_delete_marker_key_suffix",
    "bucket_notification_delete_marker_partitions",
    "bucket_notification_delete_marker_dlq",
    "cron_schedule",
    "cron_timezone",
    "cron_payload",
    "kyverno_scaling_api_version",
    "kyverno_scaling_enforcement",
    "postgres_version",
    "postgres_pooler",
    "postgres_storage_class",
    "backup_schedule",
    "barman_plugin_installed",
    "postgres_pooler_instances_dev",
    "postgres_instances_dev",
    "backup_retention_dev",
    "postgres_pooler_instances_staging",
    "postgres_instances_staging",
    "backup_retention_staging",
    "postgres_pooler_instances_prod",
    "postgres_instances_prod",
    "backup_retention_prod",
    "ceph_rgw_endpoint_dev",
    "ceph_rgw_endpoint_staging",
    "ceph_rgw_endpoint_prod",
    "ceph_bucket_storage_class",
    "gravitino_image_repository",
    "gravitino_image_tag",
    "gravitino_image_pull_policy",
    "gravitino_replicas",
    "gravitino_port",
    "gravitino_iceberg_port",
    "gravitino_service_type",
    "gravitino_service_port",
    "gravitino_catalog_name",
    "gravitino_pdb_enabled",
    "gravitino_cpu_request",
    "gravitino_cpu_limit",
    "gravitino_memory_request",
    "gravitino_memory_limit",
    "gravitino_metastore_jdbc_url",
    "gravitino_metastore_user_secret_name",
    "gravitino_metastore_user_secret_key",
    "gravitino_metastore_password_secret_name",
    "gravitino_metastore_password_secret_key",
    "gravitino_iceberg_jdbc_url",
    "gravitino_iceberg_user_secret_name",
    "gravitino_iceberg_user_secret_key",
    "gravitino_iceberg_password_secret_name",
    "gravitino_iceberg_password_secret_key",
    "gravitino_warehouse_bucket_ref",
    "gravitino_warehouse_path",
    "gravitino_warehouse_region",
    "gravitino_warehouse_endpoint_url",
    "gravitino_warehouse_path_style_access",
    "kafka_broker_url",
    "kafka_publish_topic",
    "kafka_event_name",
    "canary_success_rate_threshold",
    "canary_latency_threshold_ms",
    "flagger_operator_metrics_server",
    "flagger_load_tester_namespace",
    "flagger_load_tester_service_name",
    "flagger_load_tester_scheme",
    "flagger_load_tester_port",
    "flagger_load_tester_path",
    "flagger_load_test_smoke_path",
    "flagger_load_test_path",
    "flagger_load_test_smoke_timeout",
    "flagger_load_test_timeout",
    "flagger_prometheus_url_staging",
    "flagger_prometheus_url_prod",
    "gha_runner_chart_version",
    "gha_runner_image_tag",
    "gha_runner_max",
    "gha_runner_storage_class",
    "gha_runner_priority_class",
    "gha_runner_storage_size",
    "opencode_model",
    "opencode_version",
    "opencode_auto_review",
    "smoke_environment",
];
// END TEMPLATE VALUES PLACEHOLDERS

try {
    let lines = [
        "# Inputs used to generate this project (cargo-generate).",
        "#",
        "# `make template-update` re-renders the template with these values and",
        "# three-way merges the result into this checkout. Editing a value here",
        "# changes future regenerations only; disabling a feature does not delete",
        "# files that were generated earlier (generate fresh for structural changes).",
        "",
        "[template]",
        "version = \"" + TEMPLATE_VALUES_VERSION + "\"",
    ];
    // `--name` decides the crate name (`crate_name`), which is independent of
    // the `project_name` answer; record it so re-renders keep the same crate.
    if variable::is_set("project-name") {
        lines.push("name = \"" + template_values_escape(variable::get("project-name").to_string()) + "\"");
    }
    lines.push("");
    lines.push("[values]");
    for name in TEMPLATE_VALUES_PLACEHOLDERS {
        if variable::is_set(name) {
            let value = variable::get(name);
            let kind = type_of(value);
            if kind == "bool" {
                lines.push(name + " = " + value.to_string());
            } else if kind == "string" {
                lines.push(name + " = \"" + template_values_escape(value.to_string()) + "\"");
            } else if kind == "array" {
                // `choices` is not enforced for `--values-file`, and
                // `make template-update` replays this file, so arrays must be
                // recorded or the re-render silently falls back to the default.
                let rendered = "";
                let first = true;
                for item in value {
                    if !first {
                        rendered += ", ";
                    }
                    rendered += "\"" + template_values_escape(item.to_string()) + "\"";
                    first = false;
                }
                lines.push(name + " = [" + rendered + "]");
            }
        }
    }
    // `file::write` with an array writes one line per entry (blank lines stay).
    file::write(TEMPLATE_VALUES_PATH, lines);
    // The template ships this empty file so the directory exists for the write.
    file::delete(".cargo-generate/.gitkeep");
    print("\n📝  Recorded generation inputs in " + TEMPLATE_VALUES_PATH);
} catch (err) {
    print("\n⚠️  Could not record generation inputs (non-blocking): " + err);
    print("    Fix later with: make template-update (it needs " + TEMPLATE_VALUES_PATH + ")");
}

let has_local = variable::is_set("env_local") && variable::get("env_local").to_string() == "true";
let has_dev = (variable::is_set("env_dev") && variable::get("env_dev").to_string() == "true") || has_local;
let has_staging = variable::is_set("env_staging") && variable::get("env_staging").to_string() == "true";
let has_prod = variable::is_set("env_prod") && variable::get("env_prod").to_string() == "true";

print("\nNext steps:");
print("  1. Review the generated code");
print("  2. Update config files with your settings");
if has_local {
    print("  3. Run: make local-up  (to start the local dev environment)");
    print("  4. Deploy to a cluster: make deploy dev  (see docs/DEPLOYMENT.md)");
} else if has_staging {
    print("  3. Deploy to a cluster: make deploy staging  (see docs/DEPLOYMENT.md)");
} else if has_prod {
    print("  3. Deploy to a cluster: make deploy prod  (see docs/DEPLOYMENT.md)");
} else if has_dev {
    print("  3. Deploy to a cluster: make deploy dev  (see docs/DEPLOYMENT.md)");
} else {
    print("  3. This is a base-only project (no deploy environment selected; see docs/ENVIRONMENTS.md)");
}
