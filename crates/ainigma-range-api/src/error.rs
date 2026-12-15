use std::collections::BTreeMap;

use axum::{
    Json,
    http::{HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde::Serialize;
use utoipa::{
    IntoResponses, ToSchema,
    openapi::{Content, Ref, RefOr, response},
};

#[derive(Clone, Copy, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum Error {
    InvalidInput,
    Unauthorized,
    Forbidden,
    NotFound,
    Conflict,
    Closed,
    TooLarge,
    Throttled,
    Unavailable,
    Internal,
}

#[derive(Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct Failure {
    error: Error,
}

impl Error {
    pub(crate) fn status(self) -> StatusCode {
        match self {
            Self::InvalidInput => StatusCode::BAD_REQUEST,
            Self::Unauthorized => StatusCode::UNAUTHORIZED,
            Self::Forbidden => StatusCode::FORBIDDEN,
            Self::NotFound => StatusCode::NOT_FOUND,
            Self::Conflict => StatusCode::CONFLICT,
            Self::Closed => StatusCode::GONE,
            Self::TooLarge => StatusCode::PAYLOAD_TOO_LARGE,
            Self::Throttled => StatusCode::TOO_MANY_REQUESTS,
            Self::Unavailable => StatusCode::SERVICE_UNAVAILABLE,
            Self::Internal => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }
}

impl IntoResponse for Error {
    fn into_response(self) -> Response {
        let mut response = (self.status(), Json(Failure { error: self })).into_response();
        let retry = match self {
            Self::Throttled => Some("60"),
            Self::Unavailable => Some("2"),
            _ => None,
        };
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
            Self::Internal,
        ]
        .into_iter()
        .map(|error| {
            let status = error.status();
            let response = response::ResponseBuilder::new()
                .description(status.canonical_reason().unwrap_or_default())
                .content(
                    "application/json",
                    Content::new(Some(Ref::from_schema_name("Failure"))),
                )
                .build();
            (status.as_str().to_owned(), response.into())
        })
        .collect()
    }
}

impl From<sqlx::Error> for Error {
    fn from(error: sqlx::Error) -> Self {
        // Never return or log driver messages, query parameters, or database detail.
        let code = error.as_database_error().and_then(|e| e.code());
        match code.as_deref() {
            Some("PT400") => Self::InvalidInput,
            Some("PT401") => Self::Unauthorized,
            Some("PT403") => Self::Forbidden,
            Some("PT404") => Self::NotFound,
            Some("PT409") => Self::Conflict,
            Some("PT410") => Self::Closed,
            Some("PT429") => Self::Throttled,
            Some("PT503" | "40001" | "40P01" | "55P03" | "57014" | "57P01") => Self::Unavailable,
            Some(value) if value.starts_with("08") => Self::Unavailable,
            None if matches!(
                error,
                sqlx::Error::Io(_) | sqlx::Error::PoolClosed | sqlx::Error::PoolTimedOut
            ) =>
            {
                Self::Unavailable
            }
            _ => {
                tracing::error!("range database contract failed");
                Self::Internal
            }
        }
    }
}
