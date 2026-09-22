mod auth;
mod invitations;
mod repositories;
mod snapshot;
mod types;

use crate::platform::{
    ExternalPlatform, OrganizationSnapshot, PendingInvitation, ProviderError,
    RepositoryProvisioning,
};
use reqwest::Client;
use std::{
    collections::HashSet,
    env,
    error::Error,
    sync::Arc,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::sync::Mutex;

const DEFAULT_API_URL: &str = "https://api.github.com";

/// The runtime limits for one GitHub adapter.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct GithubLimits {
    /// The maximum pages one provider listing may read. A listing that needs
    /// more pages fails with `provider_pagination_limit_exceeded`.
    pub(crate) max_list_pages: u32,
    /// The maximum pages that one worker process keeps in the conditional
    /// cache.
    pub(crate) max_cache_pages: usize,
}

impl Default for GithubLimits {
    fn default() -> Self {
        Self {
            max_list_pages: 50,
            max_cache_pages: 512,
        }
    }
}

/// The GitHub adapter: an authenticated API client and, for App
/// authentication, the installation-token refresh state.
pub(crate) struct GithubPlatform {
    client: Client,
    app_auth: Option<Arc<Mutex<auth::AppAuthentication>>>,
    api_url: String,
    /// Page validators for conditional requests. A 304 response does not
    /// consume the provider rate limit.
    snapshot_cache: snapshot::ConditionalCache,
    /// The maximum pages one provider listing may read.
    max_list_pages: u32,
}

impl GithubPlatform {
    /// Return `true` when the environment has credentials for a GitHub
    /// adapter.
    pub(crate) fn is_configured() -> bool {
        [
            "GITHUB_TOKEN",
            "GITHUB_APP_CLIENT_ID",
            "GITHUB_APP_ID",
            "GITHUB_APP_PRIVATE_KEY",
            "GITHUB_APP_PRIVATE_KEY_PATH",
            "GITHUB_APP_INSTALLATION_ID",
        ]
        .into_iter()
        .any(|name| {
            env::var(name)
                .ok()
                .is_some_and(|value| !value.trim().is_empty())
        })
    }

    /// Build the adapter from the environment. Use `GITHUB_TOKEN` when it is
    /// set. Otherwise use a GitHub App.
    pub(crate) async fn from_env(limits: GithubLimits) -> Result<Self, Box<dyn Error>> {
        let api_url = api_url();
        if let Ok(token) = env::var("GITHUB_TOKEN")
            && !token.trim().is_empty()
        {
            tracing::info!("GitHub authentication flow selected: pre-issued token");
            return Ok(Self {
                client: auth::client(&token)?,
                app_auth: None,
                api_url,
                snapshot_cache: snapshot::ConditionalCache::new(limits.max_cache_pages),
                max_list_pages: limits.max_list_pages,
            });
        }

        let app_issuer = auth::app_issuer_from_env()?;
        let installation_id = auth::required_numeric_env("GITHUB_APP_INSTALLATION_ID")?;
        let private_key = auth::private_key_from_env()?;
        let token =
            auth::installation_token(&api_url, &app_issuer, installation_id, &private_key).await?;
        let client = auth::client(&token.token)?;
        tracing::info!("GitHub authentication flow selected: App installation token");
        let app_auth = Some(Arc::new(Mutex::new(auth::AppAuthentication::new(
            app_issuer,
            installation_id,
            private_key,
            client.clone(),
            token.ttl,
        ))));

        Ok(Self {
            client,
            app_auth,
            api_url,
            snapshot_cache: snapshot::ConditionalCache::new(limits.max_cache_pages),
            max_list_pages: limits.max_list_pages,
        })
    }

    /// Return a client with a current token. Refresh an App installation token
    /// before it expires.
    async fn authorized_client(&self) -> Result<Client, ProviderError> {
        let Some(app_auth) = &self.app_auth else {
            return Ok(self.client.clone());
        };

        let mut app_auth = app_auth.lock().await;
        if Instant::now() >= app_auth.refresh_at {
            tracing::info!("Refreshing GitHub App installation token");
            // Keep the token endpoint's own classification so a
            // deterministic 4xx is not retried as a transport failure.
            let token = app_auth.fetch_token(&self.api_url).await.map_err(|error| {
                tracing::error!(%error, "GitHub App installation token refresh failed");
                error
            })?;
            app_auth.client = auth::client(&token.token).map_err(|_| ProviderError::Transport {
                operation: "build_github_client",
            })?;
            app_auth.refresh_at = Instant::now() + token.ttl;
        }
        Ok(app_auth.client.clone())
    }
}

/// The configured API base URL, without a trailing slash.
fn api_url() -> String {
    env::var("GITHUB_API_URL")
        .unwrap_or_else(|_| DEFAULT_API_URL.to_owned())
        .trim_end_matches('/')
        .to_owned()
}

/// GitHub-specific response diagnostics for failure logging.
pub(crate) fn github_diagnostics(response: &reqwest::Response) -> [(&'static str, String); 3] {
    [
        (
            "provider_request_id",
            header_value(response, "x-github-request-id"),
        ),
        (
            "rate_limit_remaining",
            header_value(response, "x-ratelimit-remaining"),
        ),
        (
            "rate_limit_reset",
            header_value(response, "x-ratelimit-reset"),
        ),
    ]
}

/// Read one response header, or return `unknown`.
fn header_value(response: &reqwest::Response, name: &str) -> String {
    response
        .headers()
        .get(name)
        .and_then(|value| value.to_str().ok())
        .unwrap_or("unknown")
        .to_owned()
}

/// Classify and log a failed GitHub response with its diagnostics.
pub(crate) fn failed_response(
    operation: &'static str,
    response: &reqwest::Response,
) -> ProviderError {
    let status = response.status().as_u16();
    let retry_after = response
        .headers()
        .get("retry-after")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.parse::<u64>().ok())
        .and_then(|seconds| SystemTime::now().checked_add(Duration::from_secs(seconds)));
    let primary_limit_exceeded = response
        .headers()
        .get("x-ratelimit-remaining")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value == "0");
    crate::http::log_failed_status(operation, status, &github_diagnostics(response));
    if status == 429 || (status == 403 && (primary_limit_exceeded || retry_after.is_some())) {
        let retry_at = retry_after.or_else(|| {
            if !primary_limit_exceeded {
                return None;
            }
            response
                .headers()
                .get("x-ratelimit-reset")
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.parse::<u64>().ok())
                .and_then(|seconds| UNIX_EPOCH.checked_add(Duration::from_secs(seconds)))
        });
        ProviderError::rate_limited(retry_at)
    } else {
        ProviderError::Http { operation, status }
    }
}

/// Log a failed GitHub response whose body has already been consumed.
pub(crate) fn log_failed_status(
    operation: &'static str,
    status: u16,
    diagnostics: [(&'static str, String); 3],
) {
    crate::http::log_failed_status(operation, status, &diagnostics)
}

impl ExternalPlatform for GithubPlatform {
    fn membership_hint(
        &self,
        event: &str,
        action: Option<&str>,
        payload: &serde_json::Value,
    ) -> Option<(String, String)> {
        github_membership_hint(event, action, payload)
    }

    async fn active_member(
        &self,
        organization: &str,
        group_id: &str,
        user_id: &str,
    ) -> Result<Option<String>, ProviderError> {
        snapshot::active_member(
            &self.authorized_client().await?,
            &self.api_url,
            organization,
            group_id,
            user_id,
        )
        .await
    }

    fn kind(&self) -> &'static str {
        "github"
    }

    async fn user_login_by_id(&self, user_id: &str) -> Result<String, ProviderError> {
        let client = self.authorized_client().await?;
        snapshot::user_login_by_id(&client, &self.api_url, user_id).await
    }

    async fn find_pending_invitation(
        &self,
        organization: &str,
        username: Option<&str>,
        email: Option<&str>,
    ) -> Result<Option<PendingInvitation>, ProviderError> {
        let client = self.authorized_client().await?;
        invitations::find_pending_invitation(
            &client,
            &self.snapshot_cache,
            self.max_list_pages,
            &self.api_url,
            organization,
            username,
            email,
        )
        .await
    }

    async fn invite_by_email(
        &self,
        organization: &str,
        email: &str,
    ) -> Result<PendingInvitation, ProviderError> {
        let client = self.authorized_client().await?;
        invitations::email_invitation(&client, &self.api_url, organization, email).await
    }

    async fn invite_by_user_id(
        &self,
        organization: &str,
        user_id: &str,
    ) -> Result<PendingInvitation, ProviderError> {
        let client = self.authorized_client().await?;
        invitations::user_id_invitation(&client, &self.api_url, organization, user_id).await
    }

    async fn organization_snapshot<'a>(
        &self,
        organization: &str,
        unresolved_invitation_ids: &'a HashSet<&'a str>,
    ) -> Result<OrganizationSnapshot, ProviderError> {
        let client = self.authorized_client().await?;
        snapshot::organization_snapshot(
            &client,
            &self.snapshot_cache,
            self.max_list_pages,
            &self.api_url,
            organization,
            unresolved_invitation_ids,
        )
        .await
    }

    async fn find_or_create_repository(
        &self,
        organization: &str,
        template_owner: &str,
        template_name: &str,
        repository_name: &str,
        expected_description: &str,
        maintainer_user_id: &str,
    ) -> Result<RepositoryProvisioning, ProviderError> {
        let client = self.authorized_client().await?;
        repositories::find_or_create_repository(
            &client,
            &self.api_url,
            organization,
            template_owner,
            template_name,
            repository_name,
            expected_description,
            maintainer_user_id,
        )
        .await
    }

    async fn grant_maintain(
        &self,
        organization: &str,
        repository: &str,
        username: &str,
    ) -> Result<(), ProviderError> {
        let client = self.authorized_client().await?;
        repositories::grant_maintain(&client, &self.api_url, organization, repository, username)
            .await
    }
}

/// Extract the stable organization and user IDs from a `member_added` event.
/// All other events return `None`.
fn github_membership_hint(
    event: &str,
    action: Option<&str>,
    payload: &serde_json::Value,
) -> Option<(String, String)> {
    if event != "organization" || action != Some("member_added") {
        return None;
    }
    Some((
        payload
            .get("organization")?
            .get("id")?
            .as_u64()?
            .to_string(),
        payload
            .get("membership")?
            .get("user")?
            .get("id")?
            .as_u64()?
            .to_string(),
    ))
}

#[cfg(test)]
mod tests {
    use super::github_membership_hint;
    use serde_json::json;

    #[test]
    fn membership_webhook_hint_uses_only_stable_ids() {
        let payload = json!({
            "organization": {"id": 123},
            "membership": {"user": {"id": 456, "login": "untrusted-login"}}
        });
        assert_eq!(
            github_membership_hint("organization", Some("member_added"), &payload),
            Some(("123".to_owned(), "456".to_owned()))
        );
        assert_eq!(
            github_membership_hint("organization", Some("member_invited"), &payload),
            None
        );
    }
}
