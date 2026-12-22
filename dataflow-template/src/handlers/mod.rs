//! HTTP handlers.

pub mod health;
{% if kafka_source %}
pub mod events;
{% endif %}
{% if lakehouse %}
pub mod query;
{% endif %}
