use crate::platform::ProviderError;
use reqwest::{ClientBuilder, RequestBuilder, Response};
use serde::de::DeserializeOwned;
use std::time::Duration;

pub(crate) const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
pub(crate) const REQUEST_TIMEOUT: Duration = Duration::from_secs(40);

pub(crate) fn configure_client(builder: ClientBuilder) -> ClientBuilder {
    builder
        .connect_timeout(CONNECT_TIMEOUT)
        .timeout(REQUEST_TIMEOUT)
}

/// Send a request and classify transport-level failures (timeout, DNS,
/// connection errors). The function never logs request URLs or credentials.
pub(crate) async fn send(
    operation: &'static str,
    request: RequestBuilder,
) -> Result<Response, ProviderError> {
    match request.send().await {
        Ok(response) => Ok(response),
        Err(error) => {
            tracing::error!(
                operation,
                timeout = error.is_timeout(),
                "External HTTP request failed at the transport level"
            );
            Err(ProviderError::Transport { operation })
        }
    }
}

/// HTTP status classes a provider may return for a well-formed request.
/// Any other non-success status is unexpected and logged distinctly.
fn is_expected_failure_status(status: u16) -> bool {
    matches!(status, 401 | 402 | 403 | 404 | 405 | 409 | 422 | 429 | 500..=599)
}

/// Log a non-success provider response. `diagnostics` are
/// provider-specific log fields supplied by the adapter (e.g. request
/// IDs or rate-limit headers). The function never logs response bodies
/// or credentials.
pub(crate) fn log_failed_status(
    operation: &'static str,
    status: u16,
    diagnostics: &[(&str, String)],
) {
    let extra = diagnostics
        .iter()
        .map(|(name, value)| format!("{name}={value}"))
        .collect::<Vec<_>>()
        .join(" ");
    tracing::error!(
        operation,
        http_status = status,
        unexpected_status = !is_expected_failure_status(status),
        %extra,
        "External HTTP request failed"
    );
}

/// Explicitly classify a non-success provider response and log it.
pub(crate) fn failed_response(
    operation: &'static str,
    status: u16,
    diagnostics: &[(&str, String)],
) -> ProviderError {
    log_failed_status(operation, status, diagnostics);
    ProviderError::Http { operation, status }
}

/// Decode a response body that is already known to be successful. A body
/// that does not decode is an `InvalidResponse`, not a transport failure.
pub(crate) async fn decode_body<T: DeserializeOwned>(
    operation: &'static str,
    response: Response,
) -> Result<T, ProviderError> {
    let body = response.bytes().await.map_err(|error| {
        tracing::error!(
            operation,
            timeout = error.is_timeout(),
            "External HTTP response body read failed"
        );
        ProviderError::Transport { operation }
    })?;
    serde_json::from_slice(&body).map_err(|error| {
        tracing::error!(
            operation,
            line = error.line(),
            column = error.column(),
            "External HTTP response JSON was invalid"
        );
        ProviderError::InvalidResponse { operation }
    })
}
