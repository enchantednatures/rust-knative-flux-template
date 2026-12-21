//! Liveness, readiness (including worker/ingestion health), and metrics.

use std::sync::atomic::Ordering;

use axum::{
    Json,
    extract::State,
    http::StatusCode,
    response::{IntoResponse, Response},
};
use service_core::health::{self, HealthResponse};

use crate::state::AppState;

pub async fn liveness() -> Json<HealthResponse> {
    health::liveness().await
}

pub async fn readiness(State(state): State<AppState>) -> Response {
    if !state.worker.is_alive() {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(HealthResponse {
                status: "dataflow worker unavailable".into(),
            }),
        )
            .into_response();
    }
    if !state.ingestion_ready.load(Ordering::Acquire) {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(HealthResponse {
                status: "kafka ingestion not ready".into(),
            }),
        )
            .into_response();
    }

    match health::readiness(State(state.core.clone())).await {
        Ok(json) => (StatusCode::OK, json).into_response(),
        Err((status, json)) => (status, json).into_response(),
    }
}

pub async fn metrics(State(state): State<AppState>) -> Response {
    health::metrics(State(state.core.clone())).await.into_response()
}
