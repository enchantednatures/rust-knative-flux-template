//! Opt-in read-only SQL query endpoint.

use axum::{
    Json,
    body::Body,
    extract::State,
    http::{HeaderMap, HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde::Deserialize;
use serde_json::json;

use crate::lakehouse::{QueryError, validate_read_only_sql};
use crate::state::AppState;

#[derive(Debug, Deserialize)]
pub struct QueryRequest {
    pub sql: String,
}

fn constant_time_eq(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut diff = 0u8;
    for (a, b) in left.iter().zip(right.iter()) {
        diff |= a ^ b;
    }
    diff == 0
}

pub async fn handle_query(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(request): Json<QueryRequest>,
) -> Response {
    let Some(lakehouse) = state.lakehouse.clone() else {
        return (StatusCode::NOT_FOUND, Json(json!({"error": "not found"}))).into_response();
    };
    if !lakehouse.query_enabled() {
        return (StatusCode::NOT_FOUND, Json(json!({"error": "not found"}))).into_response();
    }

    if let Some(token) = lakehouse.query_token() {
        let expected = format!("Bearer {token}");
        let provided = headers
            .get(header::AUTHORIZATION)
            .and_then(|value| value.to_str().ok())
            .unwrap_or("");
        if !constant_time_eq(provided.as_bytes(), expected.as_bytes()) {
            let mut response = (
                StatusCode::UNAUTHORIZED,
                Json(json!({"error": "unauthorized"})),
            )
                .into_response();
            response
                .headers_mut()
                .insert(header::WWW_AUTHENTICATE, HeaderValue::from_static("Bearer"));
            return response;
        }
    }

    if let Err(reason) = validate_read_only_sql(&request.sql) {
        return (
            StatusCode::BAD_REQUEST,
            Json(json!({"error": reason})),
        )
            .into_response();
    }

    match lakehouse.execute(&request.sql).await {
        Ok(bytes) => Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(bytes))
            .unwrap_or_else(|_| {
                (StatusCode::INTERNAL_SERVER_ERROR, Json(json!({"error": "query failed"})))
                    .into_response()
            }),
        Err(QueryError::Busy) => (
            StatusCode::TOO_MANY_REQUESTS,
            Json(json!({"error": "too many concurrent queries"})),
        )
            .into_response(),
        Err(QueryError::Failed) => (
            StatusCode::INTERNAL_SERVER_ERROR,
            Json(json!({"error": "query failed"})),
        )
            .into_response(),
    }
}
