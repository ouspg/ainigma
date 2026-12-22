use std::collections::BTreeMap;

use axum::{
    Json,
    http::{HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde::Serialize;
use utoipa::{
    IntoResponses, ToSchema,
    openapi::{Content, Ref, RefOr, header::HeaderBuilder, response},
};

#[derive(Clone, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Error {
    InvalidInput,
    InvalidProviderUrl,
    InvalidProviderKey,
    Unauthorized,
    Forbidden,
    NotFound,
    Conflict,
    Closed,
    TooLarge,
    Throttled,
    Unavailable,
    StorageFull,
    Internal,
    // Only the three provider routes expose this separate 502 envelope.
    #[serde(skip)]
    Provider(crate::compatible::ProviderFailure),
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Failure {
    error: Error,
}

impl Error {
    pub(crate) fn status(&self) -> StatusCode {
        match self {
            Self::InvalidInput | Self::InvalidProviderUrl | Self::InvalidProviderKey => {
                StatusCode::BAD_REQUEST
            }
            Self::Provider(_) => StatusCode::BAD_GATEWAY,
            Self::Unauthorized => StatusCode::UNAUTHORIZED,
            Self::Forbidden => StatusCode::FORBIDDEN,
            Self::NotFound => StatusCode::NOT_FOUND,
            Self::Conflict => StatusCode::CONFLICT,
            Self::Closed => StatusCode::GONE,
            Self::TooLarge => StatusCode::PAYLOAD_TOO_LARGE,
            Self::Throttled => StatusCode::TOO_MANY_REQUESTS,
            Self::Unavailable => StatusCode::SERVICE_UNAVAILABLE,
            Self::StorageFull => StatusCode::INSUFFICIENT_STORAGE,
            Self::Internal => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }

    fn retry_after(&self) -> Option<&'static str> {
        match self {
            Self::Throttled => Some("60"),
            Self::Unavailable => Some("2"),
            Self::StorageFull => Some("5"),
            _ => None,
        }
    }
}

fn provider_response(body: impl Serialize, wait: Option<u32>) -> Response {
    let mut response = (StatusCode::BAD_GATEWAY, Json(body)).into_response();
    if let Some(seconds) = wait {
        response
            .headers_mut()
            .insert(header::RETRY_AFTER, seconds.into());
    }
    response
}

// Only called after the operator's session and ownership have been rechecked.
pub(crate) fn operator_reply<T: Serialize>(result: Result<T, Error>) -> Result<Response, Error> {
    match result {
        Err(Error::Provider(failure)) => {
            let wait = failure.retry_after_seconds;
            Ok(provider_response(
                crate::compatible::OperatorProviderFailure::from(failure),
                wait,
            ))
        }
        other => other.map(|value| Json(value).into_response()),
    }
}

impl IntoResponse for Error {
    fn into_response(self) -> Response {
        if let Self::Provider(failure) = self {
            return provider_response(&failure, failure.retry_after_seconds);
        }
        let retry = self.retry_after();
        let mut response = (self.status(), Json(Failure { error: self })).into_response();
        if let Some(seconds) = retry {
            response
                .headers_mut()
                .insert(header::RETRY_AFTER, HeaderValue::from_static(seconds));
        }
        response
    }
}

impl IntoResponses for Error {
    fn responses() -> BTreeMap<String, RefOr<response::Response>> {
        [
            Self::InvalidInput,
            Self::Unauthorized,
            Self::Forbidden,
            Self::NotFound,
            Self::Conflict,
            Self::Closed,
            Self::TooLarge,
            Self::Throttled,
            Self::Unavailable,
            Self::StorageFull,
            Self::Internal,
        ]
        .into_iter()
        .map(|error| {
            let status = error.status();
            let mut response = response::ResponseBuilder::new()
                .description(status.canonical_reason().unwrap_or_default())
                .content(
                    "application/json",
                    Content::new(Some(Ref::from_schema_name("Failure"))),
                );
            if let Some(seconds) = error.retry_after() {
                response = response.header(
                    "Retry-After",
                    HeaderBuilder::new()
                        .description(Some("Seconds to wait before retrying"))
                        .example(Some(seconds.into()))
                        .build(),
                );
            }
            (status.as_str().to_owned(), response.build().into())
        })
        .collect()
    }
}

impl From<sqlx::Error> for Error {
    fn from(error: sqlx::Error) -> Self {
        if matches!(
            error,
            sqlx::Error::Io(_) | sqlx::Error::PoolClosed | sqlx::Error::PoolTimedOut
        ) {
            return Self::Unavailable;
        }
        // Never return or log driver messages, query parameters, or database detail.
        let code = error.as_database_error().and_then(|e| e.code());
        Self::from_sqlstate(code.as_deref())
    }
}

impl Error {
    fn from_sqlstate(code: Option<&str>) -> Self {
        match code {
            Some("PT400") => Self::InvalidInput,
            Some("PT401") => Self::Unauthorized,
            Some("PT403") => Self::Forbidden,
            Some("PT404") => Self::NotFound,
            Some("PT409") => Self::Conflict,
            Some("PT410") => Self::Closed,
            Some("PT429") => Self::Throttled,
            Some("PT503" | "40001" | "40P01" | "55P03" | "57014" | "57P01") => Self::Unavailable,
            Some(value) if value.starts_with("08") => Self::Unavailable,
            Some("53100") => {
                tracing::error!(
                    "range database storage is full (SQLSTATE 53100), free space on the PostgreSQL volume or expand it"
                );
                Self::StorageFull
            }
            _ => {
                tracing::error!("range database contract failed");
                Self::Internal
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[tokio::test]
    async fn disk_full_gives_a_safe_retryable_response_and_actionable_log() {
        let log = crate::tests::TestLog::start();
        Error::from_sqlstate(Some("53100"));
        log.reset();
        let response = Error::from_sqlstate(Some("53100")).into_response();
        assert_eq!(response.status(), StatusCode::INSUFFICIENT_STORAGE);
        assert_eq!(response.headers()[header::RETRY_AFTER], "5");
        let bytes = axum::body::to_bytes(response.into_body(), 1024)
            .await
            .unwrap();
        let body: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(body, json!({"error":"storage_full"}));
        assert!(log.take().contains("free space on the PostgreSQL volume"));

        assert!(matches!(
            Error::from_sqlstate(Some("53200")),
            Error::Internal
        ));
        let driver = sqlx::Error::Protocol("secret driver detail 53100".into());
        assert!(matches!(Error::from(driver), Error::Internal));
        assert!(!log.take().contains("secret driver detail"));

        let spec = serde_json::to_value(crate::routes::api().1).unwrap();
        for path in ["/v1/stream", "/v1/telemetry"] {
            let failure = &spec["paths"][path]["post"]["responses"]["507"];
            assert_eq!(failure["headers"]["Retry-After"]["example"], "5");
            assert_eq!(
                failure["content"]["application/json"]["schema"]["$ref"],
                "#/components/schemas/Failure"
            );
        }
    }
}
