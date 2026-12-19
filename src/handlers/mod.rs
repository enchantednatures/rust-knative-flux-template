{%- if generation_profile != "minimal" %}
pub mod api;
{%- endif %}
pub mod events;
// Health endpoints are infrastructure: they live in `service-core` and are
// re-exported here so `handlers::health::*` paths keep working.
pub use service_core::health;
{%- if feature_postgres %}
pub mod items;
{%- endif %}
{%- if feature_kafka %}
pub mod kafka;
{%- endif %}
{%- if feature_s3 %}
pub mod storage;
{%- endif %}
{%- if workload_type == "Deployment" %}
pub mod stream;
{%- endif %}
{%- if generation_profile != "minimal" %}
pub mod validation;
{%- endif %}
