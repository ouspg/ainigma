use super::failed_response;
use crate::http::{configure_client, decode_body, send};
use crate::platform::{ProviderError, SemanticCode};
use jiff::Timestamp;
use jsonwebtoken::{Algorithm, EncodingKey, Header, encode};
use reqwest::{Client, header};
use serde::{Deserialize, Serialize};
use std::{
    env,
    error::Error,
    fs,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const API_VERSION: &str = "2026-03-10";
/// Fallback refresh interval for when the token response does not carry
/// a usable `expires_at`.
const FALLBACK_TOKEN_TTL: Duration = Duration::from_secs(50 * 60);
/// Allow time for multiple sequential requests made with the same token.
const TOKEN_REFRESH_MARGIN: Duration = Duration::from_secs(10 * 60);

/// A GitHub App installation token and the time left on it.
pub(crate) struct InstallationToken {
    pub(crate) token: String,
    pub(crate) ttl: Duration,
}

/// The GitHub App installation-token refresh state: the credentials to
/// fetch a new token, the current client, and when to refresh. The
/// worker refreshes before the token expires, so long-running polls
/// never use a stale token.
pub(crate) struct AppAuthentication {
    issuer: String,
    installation_id: u64,
    private_key: String,
    pub(crate) client: Client,
    pub(crate) refresh_at: Instant,
}

impl AppAuthentication {
    /// Create the refresh state with the TTL of the first token.
    pub(crate) fn new(
        issuer: String,
        installation_id: u64,
        private_key: String,
        client: Client,
        ttl: Duration,
    ) -> Self {
        Self {
            issuer,
            installation_id,
            private_key,
            client,
            refresh_at: Instant::now() + ttl,
        }
    }

    /// Request a new installation token.
    pub(crate) async fn fetch_token(
        &self,
        api_url: &str,
    ) -> Result<InstallationToken, ProviderError> {
        installation_token(
            api_url,
            &self.issuer,
            self.installation_id,
            &self.private_key,
        )
        .await
    }
}

/// Build an HTTP client with a bearer token and the GitHub API headers.
pub(crate) fn client(token: &str) -> Result<Client, Box<dyn Error>> {
    let mut headers = common_headers();
    headers.insert(
        header::AUTHORIZATION,
        header::HeaderValue::try_from(format!("Bearer {token}"))?,
    );

    Ok(configure_client(
        Client::builder()
            .user_agent("ainigma-external-access-worker/0.1")
            .default_headers(headers),
    )
    .build()?)
}

/// The headers that every GitHub API request needs.
fn common_headers() -> header::HeaderMap {
    let mut headers = header::HeaderMap::new();
    headers.insert(
        header::ACCEPT,
        header::HeaderValue::from_static("application/vnd.github+json"),
    );
    headers.insert(
        "x-github-api-version",
        header::HeaderValue::from_static(API_VERSION),
    );
    headers
}

#[derive(Debug, Serialize)]
struct AppClaims {
    iat: u64,
    exp: u64,
    iss: String,
}

/// Decode an optional RFC 3339 timestamp. A malformed value decodes as
/// `None` so a bad optional field does not invalidate an otherwise good
/// token response.
fn lenient_timestamp<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<Option<Timestamp>, D::Error> {
    let raw = Option::<String>::deserialize(deserializer)?;
    Ok(raw.and_then(|value| value.parse().ok()))
}

#[derive(Debug, Deserialize)]
struct InstallationTokenResponse {
    token: String,
    #[serde(default, deserialize_with = "lenient_timestamp")]
    expires_at: Option<Timestamp>,
}

/// The time left on a token from the provider-issued expiry. A missing
/// `expires_at` falls back to a fixed interval. An expiry in the past
/// means the token is already stale, so it refreshes at the next use.
/// The margin keeps in-flight requests off a token that dies
/// mid-request.
fn token_ttl(expires_at: Option<Timestamp>, now: Timestamp) -> Duration {
    let Some(expiry) = expires_at else {
        return FALLBACK_TOKEN_TTL;
    };
    let remaining_secs = expiry.as_second() - now.as_second();
    if remaining_secs <= 0 {
        return Duration::ZERO;
    }
    Duration::from_secs(remaining_secs as u64).saturating_sub(TOKEN_REFRESH_MARGIN)
}

/// Read the client ID or the app ID from the environment.
pub(crate) fn app_issuer_from_env() -> Result<String, Box<dyn Error>> {
    if let Some(client_id) = env::var("GITHUB_APP_CLIENT_ID")
        .ok()
        .filter(|value| !value.trim().is_empty())
    {
        return Ok(client_id.trim().to_owned());
    }

    let app_id = env::var("GITHUB_APP_ID").map_err(
        |_| "GITHUB_APP_CLIENT_ID or GITHUB_APP_ID must be set when GITHUB_TOKEN is absent",
    )?;
    let app_id = app_id.trim();
    if app_id.is_empty()
        || app_id == "0"
        || !app_id.chars().all(|character| character.is_ascii_digit())
    {
        return Err("GITHUB_APP_ID must be a numeric GitHub App ID".into());
    }
    Ok(app_id.to_owned())
}

/// Read a positive numeric environment variable.
pub(crate) fn required_numeric_env(name: &str) -> Result<u64, Box<dyn Error>> {
    let value =
        env::var(name).map_err(|_| format!("{name} must be set when GITHUB_TOKEN is absent"))?;
    let parsed = value
        .parse::<u64>()
        .map_err(|_| format!("{name} must be a numeric GitHub ID"))?;
    if parsed == 0 {
        return Err(format!("{name} must be greater than zero").into());
    }
    Ok(parsed)
}

/// Read the App private key from a variable or from a file. Return an error
/// when both sources are set.
pub(crate) fn private_key_from_env() -> Result<String, Box<dyn Error>> {
    let inline = env::var("GITHUB_APP_PRIVATE_KEY")
        .ok()
        .filter(|value| !value.trim().is_empty());
    let path = env::var("GITHUB_APP_PRIVATE_KEY_PATH")
        .ok()
        .filter(|value| !value.trim().is_empty());

    match (inline, path) {
        (Some(_), Some(_)) => Err(
            "set only one of GITHUB_APP_PRIVATE_KEY and GITHUB_APP_PRIVATE_KEY_PATH".into(),
        ),
        (Some(value), None) => Ok(value.replace("\\n", "\n")),
        (None, Some(path)) => Ok(fs::read_to_string(path)?),
        (None, None) => Err(
            "GITHUB_APP_PRIVATE_KEY or GITHUB_APP_PRIVATE_KEY_PATH must be set when GITHUB_TOKEN is absent".into(),
        ),
    }
}

/// Create a short-lived RS256 JWT for the GitHub App.
fn app_jwt(app_issuer: &str, private_key: &str) -> Result<String, Box<dyn Error>> {
    let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
    let claims = AppClaims {
        iat: now.saturating_sub(60),
        exp: now + 9 * 60,
        iss: app_issuer.to_owned(),
    };
    Ok(encode(
        &Header::new(Algorithm::RS256),
        &claims,
        &EncodingKey::from_rsa_pem(private_key.as_bytes())?,
    )?)
}

/// Exchange an App JWT for a short-lived installation token.
pub(crate) async fn installation_token(
    api_url: &str,
    app_issuer: &str,
    installation_id: u64,
    private_key: &str,
) -> Result<InstallationToken, ProviderError> {
    // A key that cannot produce a JWT is a deterministic credential
    // failure; it must not be retried as a transport problem.
    let jwt = app_jwt(app_issuer, private_key).map_err(|error| {
        tracing::error!(%error, "GitHub App JWT could not be created");
        ProviderError::Semantic(SemanticCode::InvalidCredentials)
    })?;
    let mut headers = common_headers();
    // Local setup failures (header/client construction) keep the
    // transport classification; they never reach the provider.
    let setup_failure = || ProviderError::Transport {
        operation: "create_installation_access_token",
    };
    headers.insert(
        header::AUTHORIZATION,
        header::HeaderValue::try_from(format!("Bearer {jwt}")).map_err(|_| setup_failure())?,
    );
    let response = send(
        "create_installation_access_token",
        configure_client(
            Client::builder()
                .user_agent("ainigma-external-access-worker/0.1")
                .default_headers(headers),
        )
        .build()
        .map_err(|_| setup_failure())?
        .post(format!(
            "{api_url}/app/installations/{installation_id}/access_tokens"
        )),
    )
    .await?;

    if !response.status().is_success() {
        // Keep the token endpoint's own classification: a 4xx there (bad
        // key, missing installation) is deterministic, not transient.
        return Err(failed_response(
            "create_installation_access_token",
            &response,
        ));
    }

    let decoded: InstallationTokenResponse =
        decode_body("create_installation_access_token", response).await?;
    Ok(InstallationToken {
        ttl: token_ttl(decoded.expires_at, Timestamp::now()),
        token: decoded.token,
    })
}

#[cfg(test)]
mod tests {
    use super::{FALLBACK_TOKEN_TTL, InstallationTokenResponse, token_ttl};
    use jiff::Timestamp;
    use std::time::Duration;

    fn timestamp(value: &str) -> Timestamp {
        value.parse::<Timestamp>().unwrap()
    }

    #[test]
    fn uses_the_provider_issued_expiry_minus_margin() {
        let now = timestamp("2026-01-01T10:00:00Z");
        assert_eq!(
            token_ttl(Some(timestamp("2026-01-01T11:00:00Z")), now),
            Duration::from_secs(50 * 60)
        );
    }

    #[test]
    fn refreshes_at_the_next_use_when_the_token_is_already_stale() {
        let now = timestamp("2026-01-01T12:00:00Z");
        assert_eq!(
            token_ttl(Some(timestamp("2026-01-01T11:00:00Z")), now),
            Duration::ZERO
        );
    }

    #[test]
    fn falls_back_when_the_expiry_is_missing() {
        let now = timestamp("2026-01-01T10:00:00Z");
        assert_eq!(token_ttl(None, now), FALLBACK_TOKEN_TTL);
    }

    #[test]
    fn a_malformed_expiry_decodes_as_missing_without_losing_the_token() {
        let decoded: InstallationTokenResponse =
            serde_json::from_str(r#"{"token":"ghs_test","expires_at":"not a timestamp"}"#)
                .expect("a malformed optional field must not fail the decode");
        assert_eq!(decoded.token, "ghs_test");
        assert_eq!(decoded.expires_at, None);
    }
}
