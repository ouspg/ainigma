use super::failed_response;
use crate::http::{configure_client, decode_body, send};
use crate::platform::{ProviderError, SemanticCode};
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
pub(crate) const INSTALLATION_TOKEN_REFRESH: Duration = Duration::from_secs(50 * 60);

/// A GitHub App installation token and its refresh schedule. The worker
/// refreshes the token before it expires, so long-running polls never use
/// a stale token.
pub(crate) struct AppAuthentication {
    issuer: String,
    installation_id: u64,
    private_key: String,
    pub(crate) client: Client,
    pub(crate) refresh_at: Instant,
}

impl AppAuthentication {
    pub(crate) fn new(
        issuer: String,
        installation_id: u64,
        private_key: String,
        client: Client,
    ) -> Self {
        Self {
            issuer,
            installation_id,
            private_key,
            client,
            refresh_at: Instant::now() + INSTALLATION_TOKEN_REFRESH,
        }
    }

    pub(crate) async fn fetch_token(&self, api_url: &str) -> Result<String, ProviderError> {
        installation_token(
            api_url,
            &self.issuer,
            self.installation_id,
            &self.private_key,
        )
        .await
    }
}

pub(crate) fn client(token: &str) -> Result<Client, Box<dyn Error>> {
    let mut headers = common_headers();
    headers.insert(
        header::AUTHORIZATION,
        header::HeaderValue::try_from(format!("Bearer {token}"))?,
    );

    Ok(configure_client(
        Client::builder()
            .user_agent("ainigma-course-access-worker/0.1")
            .default_headers(headers),
    )
    .build()?)
}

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

#[derive(Debug, Deserialize)]
struct InstallationTokenResponse {
    token: String,
}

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
) -> Result<String, ProviderError> {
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
                .user_agent("ainigma-course-access-worker/0.1")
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
        return Err(failed_response("create_installation_access_token", &response));
    }

    Ok(decode_body::<InstallationTokenResponse>(
        "create_installation_access_token",
        response,
    )
    .await?
    .token)
}
