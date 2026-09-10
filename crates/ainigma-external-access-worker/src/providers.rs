use crate::{
    github::GithubPlatform,
    platform::{
        ExternalPlatform, OrganizationSnapshot, PendingInvitation, ProviderCooldown, ProviderError,
        Repository,
    },
};
use std::{collections::HashSet, error::Error};

/// The dispatch boundary over the concrete provider adapters. Adding a
/// provider means adding its tested adapter here, not changing the
/// workflow modules.
enum ProviderAdapter {
    Github(GithubPlatform),
}

/// Every configured adapter gets the same cooldown policy.
pub(crate) struct ConfiguredPlatform {
    adapter: ProviderAdapter,
    cooldown: ProviderCooldown,
}

impl ExternalPlatform for ConfiguredPlatform {
    fn membership_hint(
        &self,
        event: &str,
        action: Option<&str>,
        payload: &serde_json::Value,
    ) -> Option<(String, String)> {
        match &self.adapter {
            ProviderAdapter::Github(platform) => platform.membership_hint(event, action, payload),
        }
    }

    async fn active_member(
        &self,
        organization: &str,
        group_id: &str,
        user_id: &str,
    ) -> Result<Option<String>, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform
                            .active_member(organization, group_id, user_id)
                            .await
                    }
                }
            })
            .await
    }

    fn kind(&self) -> &'static str {
        match &self.adapter {
            ProviderAdapter::Github(platform) => platform.kind(),
        }
    }

    fn is_rate_limited(&self) -> bool {
        self.cooldown.retry_at().is_some()
    }

    fn supports(&self, provider_kind: &str, provider_issuer: &str) -> bool {
        match &self.adapter {
            ProviderAdapter::Github(platform) => platform.supports(provider_kind, provider_issuer),
        }
    }

    async fn user_login_by_id(&self, user_id: &str) -> Result<String, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => platform.user_login_by_id(user_id).await,
                }
            })
            .await
    }

    async fn find_pending_invitation(
        &self,
        organization: &str,
        username: Option<&str>,
        email: Option<&str>,
    ) -> Result<Option<PendingInvitation>, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform
                            .find_pending_invitation(organization, username, email)
                            .await
                    }
                }
            })
            .await
    }

    async fn invite_by_email(
        &self,
        organization: &str,
        email: &str,
    ) -> Result<PendingInvitation, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform.invite_by_email(organization, email).await
                    }
                }
            })
            .await
    }

    async fn invite_by_user_id(
        &self,
        organization: &str,
        user_id: &str,
    ) -> Result<PendingInvitation, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform.invite_by_user_id(organization, user_id).await
                    }
                }
            })
            .await
    }

    async fn organization_snapshot<'a>(
        &self,
        organization: &str,
        unresolved_invitation_ids: &'a HashSet<&'a str>,
    ) -> Result<OrganizationSnapshot, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform
                            .organization_snapshot(organization, unresolved_invitation_ids)
                            .await
                    }
                }
            })
            .await
    }

    async fn find_or_create_repository(
        &self,
        organization: &str,
        template_owner: &str,
        template_name: &str,
        repository_name: &str,
        expected_description: &str,
    ) -> Result<Repository, ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform
                            .find_or_create_repository(
                                organization,
                                template_owner,
                                template_name,
                                repository_name,
                                expected_description,
                            )
                            .await
                    }
                }
            })
            .await
    }

    async fn grant_maintain(
        &self,
        organization: &str,
        repository: &str,
        username: &str,
    ) -> Result<(), ProviderError> {
        self.cooldown
            .run(async {
                match &self.adapter {
                    ProviderAdapter::Github(platform) => {
                        platform
                            .grant_maintain(organization, repository, username)
                            .await
                    }
                }
            })
            .await
    }
}

/// The configured provider adapters.
pub(crate) struct PlatformRegistry {
    platforms: Vec<ConfiguredPlatform>,
}

impl PlatformRegistry {
    /// Build the registry from the environment. Return an error when no
    /// adapter is configured.
    pub(crate) async fn from_env() -> Result<Self, Box<dyn Error>> {
        let mut platforms = Vec::new();

        if GithubPlatform::is_configured() {
            platforms.push(ConfiguredPlatform {
                adapter: ProviderAdapter::Github(GithubPlatform::from_env().await?),
                cooldown: ProviderCooldown::default(),
            });
        }

        if platforms.is_empty() {
            return Err("no external provider adapter is configured".into());
        }

        Ok(Self { platforms })
    }

    /// Iterate over the configured adapters.
    pub(crate) fn iter(&self) -> impl Iterator<Item = &ConfiguredPlatform> {
        self.platforms.iter()
    }

    /// Return the adapter for one provider instance, if the registry has one.
    pub(crate) fn find(
        &self,
        provider_kind: &str,
        provider_issuer: &str,
    ) -> Option<&ConfiguredPlatform> {
        self.platforms
            .iter()
            .find(|platform| platform.supports(provider_kind, provider_issuer))
    }
}
