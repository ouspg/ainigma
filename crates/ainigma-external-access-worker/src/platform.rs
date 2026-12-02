use std::{
    collections::HashSet,
    error::Error,
    fmt,
    future::Future,
    sync::Mutex,
    time::{Duration, SystemTime},
};

/// Provider-neutral result shapes used by the offering access workflow.
/// Provider-specific HTTP details stay inside the adapter.
/// A pending provider invitation. The ID is stable at the provider.
#[derive(Debug, serde::Deserialize)]
pub(crate) struct PendingInvitation {
    pub(crate) id: String,
    pub(crate) login: Option<String>,
    pub(crate) email: Option<String>,
}

#[derive(Debug)]
pub(crate) struct OrganizationSnapshot {
    pub(crate) organization_id: String,
    pub(crate) active_members: std::collections::HashMap<String, String>,
    pub(crate) pending_invitations: std::collections::HashMap<String, PendingInvitation>,
    pub(crate) accepted_invitations: std::collections::HashMap<String, AcceptedInvitation>,
}

#[derive(Debug)]
pub(crate) struct AcceptedInvitation {
    pub(crate) user_id: String,
}

impl OrganizationSnapshot {
    /// Return the current login when the user ID is an active member.
    pub(crate) fn active_member_username(&self, user_id: &str) -> Option<&str> {
        self.active_members.get(user_id).map(String::as_str)
    }

    /// Return the pending invitation for one invitation ID.
    pub(crate) fn pending_invitation(&self, invitation_id: &str) -> Option<&PendingInvitation> {
        self.pending_invitations.get(invitation_id)
    }

    /// Return the acceptance record for one invitation ID.
    pub(crate) fn accepted_invitation(&self, invitation_id: &str) -> Option<&AcceptedInvitation> {
        self.accepted_invitations.get(invitation_id)
    }

    /// The stable provider group ID.
    pub(crate) fn organization_id(&self) -> &str {
        &self.organization_id
    }
}

/// A provider repository selected by the worker after provider-side checks.
#[derive(Clone, Debug)]
pub(crate) struct Repository {
    pub(crate) id: String,
    pub(crate) name: String,
    pub(crate) html_url: String,
}

/// Whether repository access still needs to be granted to the course user.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RepositoryAccess {
    /// The user already has sufficient access on an adopted repository.
    AlreadyMaintained,
    /// The worker must grant `maintain` after repository verification.
    GrantRequired,
}

/// A repository selected for durable provisioning and the access action, if
/// any, that remains to be performed.
#[derive(Clone, Debug)]
pub(crate) struct RepositoryProvisioning {
    pub(crate) repository: Repository,
    pub(crate) access: RepositoryAccess,
}

/// Explicit classification of a failed provider operation.
///
/// Adapters classify what happened. The worker layer decides the durability
/// policy (bounded retry, state recording, logging) from this type, so the
/// policy is the same for every provider.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum ProviderError {
    /// The provider must not be contacted before this deadline.
    RateLimited { retry_at: SystemTime },
    /// The provider API answered with a non-success HTTP status.
    Http {
        operation: &'static str,
        status: u16,
    },
    /// The request did not complete at the transport level
    /// (timeout, DNS failure, connection error).
    Transport { operation: &'static str },
    /// The provider answered with success but the response body was not decodable.
    InvalidResponse { operation: &'static str },
    /// A provider-specific semantic outcome that is not an HTTP failure.
    Semantic(SemanticCode),
}

/// Provider-specific semantic outcomes: deterministic facts about the
/// provider's state, distinct from transport or HTTP failures.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SemanticCode {
    PendingInvitationNotFound,
    InvalidInvitationTarget,
    UnsupportedExternalProvider,
    /// The configured application credentials are invalid (e.g. the App
    /// private key does not produce a JWT the provider accepts).
    InvalidCredentials,
    /// The requested external user ID is not usable by this provider.
    InvalidExternalUserId,
    /// An invitation for this identity already exists.
    InvitationAlreadyExists,
    /// The organization requires SSO, so its members cannot be listed.
    SingleSignOnRequired,
    /// A provider listing did not end before the adapter page limit.
    PaginationLimitExceeded,
    /// A repository with this name exists but does not match our marker.
    RepositoryNameCollision,
    /// The template repository does not exist.
    RepositoryTemplateNotFound,
    /// The template repository is not public.
    RepositoryTemplateNotPublic,
    /// The template repository is not enabled as a template.
    RepositoryTemplateNotEnabled,
    /// The existing repository was generated from an unexpected template.
    RepositoryTemplateMismatch,
    /// The repository response lacks template provenance.
    RepositoryTemplateProvenanceUnavailable,
    /// The generated repository has no commits yet.
    RepositoryContentMissing,
    /// Repository generation conflicted; the repository may exist now.
    RepositoryCreateConflict,
    /// The collaborator permission grant is pending invitation acceptance.
    RepositoryCollaboratorInvitationPending,
}

impl SemanticCode {
    /// The stable code persisted to job tables and used in logs.
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::PendingInvitationNotFound => "pending_invitation_not_found",
            Self::InvalidInvitationTarget => "invalid_invitation_target",
            Self::UnsupportedExternalProvider => "unsupported_external_provider",
            Self::InvalidCredentials => "invalid_credentials",
            Self::InvalidExternalUserId => "invalid_external_user_id",
            Self::InvitationAlreadyExists => "invitation_already_exists",
            Self::SingleSignOnRequired => "sso_required",
            Self::PaginationLimitExceeded => "provider_pagination_limit_exceeded",
            Self::RepositoryNameCollision => "repository_name_collision",
            Self::RepositoryTemplateNotFound => "repository_template_not_found",
            Self::RepositoryTemplateNotPublic => "repository_template_not_public",
            Self::RepositoryTemplateNotEnabled => "repository_template_not_enabled",
            Self::RepositoryTemplateMismatch => "repository_template_mismatch",
            Self::RepositoryTemplateProvenanceUnavailable => {
                "repository_template_provenance_unavailable"
            }
            Self::RepositoryContentMissing => "repository_content_missing",
            Self::RepositoryCreateConflict => "repository_create_conflict",
            Self::RepositoryCollaboratorInvitationPending => {
                "repository_collaborator_invitation_pending"
            }
        }
    }

    /// Whether retrying the same operation can plausibly succeed.
    /// Only outcomes where the provider state may have changed (or the check
    /// was too early) are retryable; everything else is deterministic.
    pub(crate) fn is_retryable(self) -> bool {
        matches!(
            self,
            Self::RepositoryTemplateProvenanceUnavailable
                | Self::RepositoryContentMissing
                | Self::RepositoryCreateConflict
                | Self::RepositoryCollaboratorInvitationPending
        )
    }
}

impl ProviderError {
    /// Use the provider's deadline when known, with a conservative fallback.
    pub(crate) fn rate_limited(retry_at: Option<SystemTime>) -> Self {
        let now = SystemTime::now();
        Self::RateLimited {
            retry_at: retry_at
                .unwrap_or(now + Duration::from_secs(60))
                .max(now + Duration::from_secs(1)),
        }
    }

    /// Whether retrying the same operation can plausibly succeed.
    ///
    /// HTTP failures are retryable only for 429 and 5xx. Explicit rate-limit
    /// responses carry a deadline in `ProviderError::RateLimited`.
    pub(crate) fn is_retryable(&self) -> bool {
        match self {
            Self::RateLimited { .. } => true,
            Self::Http { status, .. } => matches!(*status, 429 | 500..=599),
            Self::Transport { .. } => true,
            Self::InvalidResponse { .. } => false,
            Self::Semantic(code) => code.is_retryable(),
        }
    }

    /// The stable code persisted to job tables and used in logs.
    pub(crate) fn code(&self) -> String {
        match self {
            Self::RateLimited { .. } => "rate_limited".to_owned(),
            Self::Http { operation, status } => format!("{operation}_http_{status}"),
            Self::Transport { operation } => format!("{operation}_transport"),
            Self::InvalidResponse { operation } => format!("{operation}_response_invalid"),
            Self::Semantic(code) => code.as_str().to_owned(),
        }
    }
}

impl fmt::Display for ProviderError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.code())
    }
}

impl Error for ProviderError {}

/// Per-provider cooldown shared across workflows. Rejects calls until the
/// deadline instead of sleeping while a repository job's lease is held.
/// Kept in memory; durable job retries remain in the database.
#[derive(Default)]
pub(crate) struct ProviderCooldown {
    retry_at: Mutex<Option<SystemTime>>,
}

impl ProviderCooldown {
    /// Return the active deadline, if the provider must not be contacted.
    pub(crate) fn retry_at(&self) -> Option<SystemTime> {
        self.retry_at
            .lock()
            .expect("provider cooldown lock poisoned")
            .filter(|deadline| *deadline > SystemTime::now())
    }

    /// Run one provider operation. Reject the call while a cooldown is active,
    /// and record the deadline from a rate-limit error.
    pub(crate) async fn run<T>(
        &self,
        operation: impl Future<Output = Result<T, ProviderError>>,
    ) -> Result<T, ProviderError> {
        if let Some(retry_at) = self.retry_at() {
            return Err(ProviderError::RateLimited { retry_at });
        }
        let result = operation.await;
        if let Err(ProviderError::RateLimited { retry_at }) = &result {
            let mut deadline = self
                .retry_at
                .lock()
                .expect("provider cooldown lock poisoned");
            *deadline = Some(deadline.map_or(*retry_at, |previous| previous.max(*retry_at)));
            tracing::warn!(
                ?retry_at,
                "Provider requests paused until rate-limit cooldown expires"
            );
        }
        result
    }
}

/// The contract the offering workflow uses to talk to an external provider.
/// A new provider is an adapter that implements this trait; the workflow
/// modules stay unchanged.
///
/// All fallible methods return `ProviderError`; the worker layer applies the
/// durability policy (`is_retryable`, state recording, logging) once, not
/// per provider.
///
/// The `organization` parameter of the group-scoped methods is the handle
/// of the *member group* the offering uses: an organization on GitHub, a
/// team on providers where membership is team-based (e.g. Forgejo). It
/// is the value stored as `expected_external_group_handle`.
///
/// Adapters must uphold the verification obligations documented on
/// `find_or_create_repository`; the worker's idempotency depends on them.
pub(crate) trait ExternalPlatform {
    fn kind(&self) -> &'static str;

    /// Workflows check this before claiming work or processing another record.
    fn is_rate_limited(&self) -> bool {
        false
    }

    /// A provider kind may have several configured instances. An adapter can
    /// override this when it only supports selected ones.
    fn supports(&self, provider_kind: &str, _provider_issuer: &str) -> bool {
        self.kind() == provider_kind
    }

    async fn user_login_by_id(&self, user_id: &str) -> Result<String, ProviderError>;

    /// Extract stable group/user IDs only as a hint for a fresh provider check.
    fn membership_hint(
        &self,
        _event: &str,
        _action: Option<&str>,
        _payload: &serde_json::Value,
    ) -> Option<(String, String)> {
        None
    }

    /// Verify both the stored group ID and user ID, returning the current login
    /// only for active membership. Absence here must not revoke local access.
    async fn active_member(
        &self,
        organization: &str,
        group_id: &str,
        user_id: &str,
    ) -> Result<Option<String>, ProviderError>;

    async fn find_pending_invitation(
        &self,
        organization: &str,
        username: Option<&str>,
        email: Option<&str>,
    ) -> Result<Option<PendingInvitation>, ProviderError>;

    async fn invite_by_email(
        &self,
        organization: &str,
        email: &str,
    ) -> Result<PendingInvitation, ProviderError>;

    async fn invite_by_user_id(
        &self,
        organization: &str,
        user_id: &str,
    ) -> Result<PendingInvitation, ProviderError>;

    /// A point-in-time view of the member group. A provider that cannot
    /// report invitation acceptance by invitation ID (e.g. Forgejo) may
    /// return an empty `accepted_invitations`; the worker then falls
    /// back to confirming the invited identity as an active member under
    /// its stable external user ID.
    async fn organization_snapshot<'a>(
        &self,
        organization: &str,
        unresolved_invitation_ids: &'a HashSet<&'a str>,
    ) -> Result<OrganizationSnapshot, ProviderError>;

    /// Idempotently ensure the participant repository exists and return it.
    ///
    /// If an existing private repository already grants the user identified by
    /// `maintainer_user_id`
    /// maintain-level access, the adapter adopts it unchanged. Otherwise it
    /// must verify a repository before returning it: it must be private,
    /// carry the `expected_description` marker, be generated from the given
    /// template, and have content. The worker records the job complete on the
    /// returned value, so an unverified repository corrupts the durable job
    /// state.
    async fn find_or_create_repository(
        &self,
        organization: &str,
        template_owner: &str,
        template_name: &str,
        repository_name: &str,
        expected_description: &str,
        maintainer_user_id: &str,
    ) -> Result<RepositoryProvisioning, ProviderError>;

    async fn grant_maintain(
        &self,
        organization: &str,
        repository: &str,
        username: &str,
    ) -> Result<(), ProviderError>;
}
