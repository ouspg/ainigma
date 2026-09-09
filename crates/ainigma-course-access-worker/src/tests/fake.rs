//! Test-only external platform state.
//!
//! [`FakePlatform`] implements the same [`ExternalPlatform`] contract as the
//! real adapters, but its "provider" is in-memory state. It simulates the
//! provider semantics the worker's durability policy depends on:
//!
//! - Invitations are persistent provider state: they survive a worker
//!   "restart" (a new handle over the same state) and a duplicate send is
//!   rejected with [`SemanticCode::InvitationAlreadyExists`].
//! - Repository generation is idempotent: an existing repository is
//!   verified (marker, template provenance, content) before it is returned,
//!   upholding the same obligations as the real adapters.
//! - A collaborator grant for a non-member stays pending until the
//!   recipient accepts it ([`SemanticCode::RepositoryCollaboratorInvitationPending`]).
//!
//! Tests inject bounded failures per operation to simulate transient
//! outages, rate limits with a deadline, and deterministic semantic
//! outcomes. The fake never performs I/O and is not part of the production
//! [`PlatformRegistry`](crate::providers::PlatformRegistry); integration
//! tests pass it to the same workflow functions the binary calls.

use crate::platform::{
    AcceptedInvitation, ExternalPlatform, OrganizationSnapshot, PendingInvitation, ProviderError,
    Repository, SemanticCode,
};
use std::{
    collections::{HashMap, HashSet},
    sync::{Arc, Mutex},
    time::SystemTime,
};

/// Operation names used for failure injection and call inspection.
pub(super) mod op {
    pub const USER_LOGIN_BY_ID: &str = "user_login_by_id";
    pub const FIND_PENDING_INVITATION: &str = "find_pending_invitation";
    pub const INVITE_BY_EMAIL: &str = "invite_by_email";
    pub const INVITE_BY_USER_ID: &str = "invite_by_user_id";
    pub const ORGANIZATION_SNAPSHOT: &str = "organization_snapshot";
    pub const ACTIVE_MEMBER: &str = "active_member";
    pub const FIND_OR_CREATE_REPOSITORY: &str = "find_or_create_repository";
    pub const GRANT_MAINTAIN: &str = "grant_maintain";
}

/// Bounded, per-operation failure injection.
#[derive(Clone, Debug)]
enum Failure {
    /// Fail the next `count` calls, then clear itself.
    Next(ProviderError, u32),
    /// Fail every call until cleared.
    Always(ProviderError),
}

impl Failure {
    /// Consume one failure: decrement a bounded injection and return the
    /// error to return to the caller.
    fn take(&mut self) -> ProviderError {
        match self {
            Failure::Next(error, count) => {
                *count -= 1;
                error.clone()
            }
            Failure::Always(error) => error.clone(),
        }
    }

    fn is_exhausted(&self) -> bool {
        matches!(self, Failure::Next(_, 0))
    }
}

#[derive(Debug, Clone)]
struct Invitation {
    id: String,
    organization: String,
    email: Option<String>,
    user_id: String,
    login: String,
    accepted: bool,
}

/// A generated repository in the fake provider state.
#[derive(Debug, Clone)]
struct FakeRepository {
    id: String,
    name: String,
    organization: String,
    html_url: String,
    description: String,
    /// The template the repository was generated from, or `None` when the
    /// repository predates provenance tracking.
    template: Option<(String, String)>,
    has_content: bool,
    collaborators: Vec<String>,
    pending_collaborators: Vec<String>,
}

#[derive(Debug, Clone)]
struct Template {
    owner: String,
    name: String,
    public: bool,
    is_template: bool,
    has_content: bool,
}

#[derive(Debug)]
struct State {
    kind: &'static str,
    group_id: String,
    group_handle: String,
    users: HashMap<String, String>,
    invitations: Vec<Invitation>,
    members: HashMap<String, String>,
    repositories: Vec<FakeRepository>,
    template: Option<Template>,
    failures: HashMap<&'static str, Failure>,
    calls: Vec<String>,
    rate_limited_until: Option<SystemTime>,
    sequence: u64,
}

impl Default for State {
    fn default() -> Self {
        Self {
            kind: "fake",
            group_id: "fake-group-1".to_owned(),
            group_handle: "fake-group".to_owned(),
            users: HashMap::new(),
            invitations: Vec::new(),
            members: HashMap::new(),
            repositories: Vec::new(),
            template: Some(Template {
                owner: "fake-templates".to_owned(),
                name: "fake-submission-template".to_owned(),
                public: true,
                is_template: true,
                has_content: true,
            }),
            failures: HashMap::new(),
            calls: Vec::new(),
            rate_limited_until: None,
            sequence: 0,
        }
    }
}

impl State {
    fn next_invitation_id(&mut self) -> String {
        self.sequence += 1;
        format!("fake-invitation-{}", self.sequence)
    }

    /// The stable identity a recipient gets when an email invitation is
    /// accepted. The identity is stable per email so a repeated send for
    /// the same address binds the same user.
    fn identity_for_email(&mut self, email: &str) -> (String, String) {
        let login = email.split('@').next().unwrap_or("user").to_owned();
        if let Some(invitation) = self
            .invitations
            .iter()
            .find(|invitation| invitation.email.as_deref() == Some(email))
        {
            return (invitation.user_id.clone(), invitation.login.clone());
        }
        self.sequence += 1;
        (format!("fake-user-{}", self.sequence), login)
    }

    fn record_call(&mut self, operation: &str, target: &str) {
        self.calls.push(format!("{operation}:{target}"));
    }

    fn next_failure(&mut self, operation: &'static str) -> Option<ProviderError> {
        let error = self.failures.get_mut(operation)?.take();
        if self
            .failures
            .get(operation)
            .is_some_and(Failure::is_exhausted)
        {
            self.failures.remove(operation);
        }
        // A rate-limited outcome pauses the platform until its deadline,
        // like the production cooldown does.
        if let ProviderError::RateLimited { retry_at } = &error {
            let until = self.rate_limited_until.get_or_insert(*retry_at);
            if *retry_at > *until {
                *until = *retry_at;
            }
        }
        Some(error)
    }
}

/// A handle to the fake provider. Cheap to clone; [`FakePlatform::restart`]
/// is the explicit "worker restart" over the same persistent state.
#[derive(Clone, Debug)]
pub(super) struct FakePlatform {
    state: Arc<Mutex<State>>,
}

impl FakePlatform {
    pub(super) fn new() -> Self {
        Self::with_kind("fake")
    }

    /// A fake for a dedicated provider kind (e.g. the orchestration
    /// tests' `fake-orch` offering), so an unfiltered pass only touches
    /// that kind's records and webhook deliveries.
    pub(super) fn with_kind(kind: &'static str) -> Self {
        Self {
            state: Arc::new(Mutex::new(State {
                kind,
                ..Default::default()
            })),
        }
    }

    /// A new handle over the same provider state: simulates a worker
    /// restart. The provider's persistent state (invitations, members,
    /// repositories, call log) survives; only the in-memory cooldown
    /// deadline is part of the provider state here, as in production.
    pub(super) fn restart(&self) -> Self {
        self.clone()
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state
            .lock()
            .expect("fake platform state lock poisoned")
    }

    // --- provider state setup ---

    /// Register an existing provider user (for `invite_by_user_id` and
    /// `user_login_by_id`).
    pub(super) fn add_user(&self, user_id: &str, login: &str) {
        self.state()
            .users
            .insert(user_id.to_owned(), login.to_owned());
    }

    pub(super) fn add_member(&self, user_id: &str, login: &str) {
        self.add_user(user_id, login);
        self.state()
            .members
            .insert(user_id.to_owned(), login.to_owned());
    }

    pub(super) fn remove_all_members(&self) {
        self.state().members.clear();
    }

    /// A pending invitation sent outside the worker, e.g. manually in the
    /// provider UI. Returns the invitation ID.
    pub(super) fn seed_pending_invitation(&self, organization: &str, email: &str) -> String {
        let mut state = self.state();
        let (user_id, login) = state.identity_for_email(email);
        let id = state.next_invitation_id();
        state.invitations.push(Invitation {
            id: id.clone(),
            organization: organization.to_owned(),
            email: Some(email.to_owned()),
            user_id,
            login,
            accepted: false,
        });
        id
    }

    pub(super) fn accept_all_invitations(&self) {
        let mut state = self.state();
        let accepted: Vec<(String, String)> = state
            .invitations
            .iter()
            .filter(|invitation| !invitation.accepted)
            .map(|invitation| (invitation.user_id.clone(), invitation.login.clone()))
            .collect();
        for invitation in &mut state.invitations {
            invitation.accepted = true;
        }
        for (user_id, login) in accepted {
            state.users.insert(user_id.clone(), login.clone());
            state.members.insert(user_id, login);
        }
    }

    /// The recipient accepts a repository collaborator invitation.
    pub(super) fn accept_repository_invitation(&self, repository_name: &str, login: &str) {
        let mut state = self.state();
        let Some(repository) = state
            .repositories
            .iter_mut()
            .find(|repository| repository.name == repository_name)
        else {
            return;
        };
        repository
            .pending_collaborators
            .retain(|pending| pending != login);
        if !repository
            .collaborators
            .iter()
            .any(|granted| granted == login)
        {
            repository.collaborators.push(login.to_owned());
        }
    }

    /// Point the fake at a different group (ID and handle) to simulate
    /// an ID mismatch between the database expectation and the provider.
    pub(super) fn set_group(&self, group_id: &str, group_handle: &str) {
        let mut state = self.state();
        state.group_id = group_id.to_owned();
        state.group_handle = group_handle.to_owned();
    }

    pub(super) fn set_group_id(&self, group_id: &str) {
        self.state().group_id = group_id.to_owned();
    }

    // --- failure injection ---

    /// Fail the next call of the operation once, then clear.
    pub(super) fn fail_next(&self, operation: &'static str, error: ProviderError) {
        self.state()
            .failures
            .insert(operation, Failure::Next(error, 1));
    }

    /// Fail every call of the operation until cleared.
    pub(super) fn fail_always(&self, operation: &'static str, error: ProviderError) {
        self.state()
            .failures
            .insert(operation, Failure::Always(error));
    }

    // --- inspection ---

    pub(super) fn call_count(&self, operation: &str) -> u32 {
        self.state()
            .calls
            .iter()
            .filter(|call| call.starts_with(operation))
            .count() as u32
    }

    pub(super) fn calls(&self) -> Vec<String> {
        self.state().calls.clone()
    }

    pub(super) fn has_repository(&self, name: &str) -> bool {
        self.state()
            .repositories
            .iter()
            .any(|repository| repository.name == name)
    }

    pub(super) fn is_rate_limited(&self) -> bool {
        self.state()
            .rate_limited_until
            .is_some_and(|until| until > SystemTime::now())
    }

    /// Verify a repository before it is returned: the marker must match,
    /// the template provenance must match the requested template, and the
    /// repository must have content. The worker's idempotency depends on
    /// an unverified repository never being handed back.
    fn verify_repository(
        repository: &FakeRepository,
        template_owner: &str,
        template_name: &str,
        expected_description: &str,
    ) -> Result<(), ProviderError> {
        if repository.description != expected_description {
            return Err(ProviderError::Semantic(
                SemanticCode::RepositoryNameCollision,
            ));
        }
        match repository.template.as_ref() {
            None => {
                return Err(ProviderError::Semantic(
                    SemanticCode::RepositoryTemplateProvenanceUnavailable,
                ));
            }
            Some((owner, name)) if owner != template_owner || name != template_name => {
                return Err(ProviderError::Semantic(
                    SemanticCode::RepositoryTemplateMismatch,
                ));
            }
            Some(_) => {}
        }
        if !repository.has_content {
            return Err(ProviderError::Semantic(
                SemanticCode::RepositoryContentMissing,
            ));
        }
        Ok(())
    }
}

impl Default for FakePlatform {
    fn default() -> Self {
        Self::new()
    }
}

impl ExternalPlatform for FakePlatform {
    fn membership_hint(
        &self,
        event: &str,
        action: Option<&str>,
        payload: &serde_json::Value,
    ) -> Option<(String, String)> {
        if event != "organization" || action != Some("member_added") {
            return None;
        }
        fn id(value: &serde_json::Value) -> Option<String> {
            value
                .as_str()
                .map(str::to_owned)
                .or_else(|| value.as_u64().map(|id| id.to_string()))
        }
        Some((
            id(payload.get("organization")?.get("id")?)?,
            id(payload.get("membership")?.get("user")?.get("id")?)?,
        ))
    }

    fn kind(&self) -> &'static str {
        self.state().kind
    }

    fn is_rate_limited(&self) -> bool {
        self.is_rate_limited()
    }

    async fn active_member(
        &self,
        organization: &str,
        group_id: &str,
        user_id: &str,
    ) -> Result<Option<String>, ProviderError> {
        let mut state = self.state();
        state.record_call(op::ACTIVE_MEMBER, user_id);
        if let Some(error) = state.next_failure(op::ACTIVE_MEMBER) {
            return Err(error);
        }
        if organization != state.group_handle || group_id != state.group_id {
            return Err(ProviderError::InvalidResponse {
                operation: "active_member",
            });
        }
        Ok(state.members.get(user_id).cloned())
    }

    async fn user_login_by_id(&self, user_id: &str) -> Result<String, ProviderError> {
        let mut state = self.state();
        state.record_call(op::USER_LOGIN_BY_ID, user_id);
        if let Some(error) = state.next_failure(op::USER_LOGIN_BY_ID) {
            return Err(error);
        }
        state
            .users
            .get(user_id)
            .cloned()
            .ok_or(ProviderError::Http {
                operation: "user_lookup",
                status: 404,
            })
    }

    async fn find_pending_invitation(
        &self,
        organization: &str,
        username: Option<&str>,
        email: Option<&str>,
    ) -> Result<Option<PendingInvitation>, ProviderError> {
        let mut state = self.state();
        state.record_call(op::FIND_PENDING_INVITATION, organization);
        if let Some(error) = state.next_failure(op::FIND_PENDING_INVITATION) {
            return Err(error);
        }
        Ok(state
            .invitations
            .iter()
            .find(|invitation| {
                invitation.organization == organization
                    && !invitation.accepted
                    && (username.is_some_and(|username| invitation.login == username)
                        || email.is_some_and(|email| invitation.email.as_deref() == Some(email)))
            })
            .map(|invitation| PendingInvitation {
                id: invitation.id.clone(),
                login: Some(invitation.login.clone()),
                email: invitation.email.clone(),
            }))
    }

    async fn invite_by_email(
        &self,
        organization: &str,
        email: &str,
    ) -> Result<PendingInvitation, ProviderError> {
        let mut state = self.state();
        state.record_call(op::INVITE_BY_EMAIL, email);
        if let Some(error) = state.next_failure(op::INVITE_BY_EMAIL) {
            return Err(error);
        }
        if state.invitations.iter().any(|invitation| {
            invitation.organization == organization
                && !invitation.accepted
                && invitation.email.as_deref() == Some(email)
        }) {
            return Err(ProviderError::Semantic(
                SemanticCode::InvitationAlreadyExists,
            ));
        }
        let (user_id, login) = state.identity_for_email(email);
        let id = state.next_invitation_id();
        state.invitations.push(Invitation {
            id: id.clone(),
            organization: organization.to_owned(),
            email: Some(email.to_owned()),
            user_id,
            login: login.clone(),
            accepted: false,
        });
        Ok(PendingInvitation {
            id,
            login: Some(login),
            email: Some(email.to_owned()),
        })
    }

    async fn invite_by_user_id(
        &self,
        organization: &str,
        user_id: &str,
    ) -> Result<PendingInvitation, ProviderError> {
        let mut state = self.state();
        state.record_call(op::INVITE_BY_USER_ID, user_id);
        if let Some(error) = state.next_failure(op::INVITE_BY_USER_ID) {
            return Err(error);
        }
        let Some(login) = state.users.get(user_id).cloned() else {
            return Err(ProviderError::Semantic(SemanticCode::InvalidExternalUserId));
        };
        if state.invitations.iter().any(|invitation| {
            invitation.organization == organization
                && !invitation.accepted
                && invitation.user_id == user_id
        }) {
            return Err(ProviderError::Semantic(
                SemanticCode::InvitationAlreadyExists,
            ));
        }
        let id = state.next_invitation_id();
        state.invitations.push(Invitation {
            id: id.clone(),
            organization: organization.to_owned(),
            email: None,
            user_id: user_id.to_owned(),
            login: login.clone(),
            accepted: false,
        });
        Ok(PendingInvitation {
            id,
            login: Some(login),
            email: None,
        })
    }

    async fn organization_snapshot<'a>(
        &self,
        organization: &str,
        unresolved_invitation_ids: &'a HashSet<&'a str>,
    ) -> Result<OrganizationSnapshot, ProviderError> {
        let mut state = self.state();
        state.record_call(op::ORGANIZATION_SNAPSHOT, organization);
        if let Some(error) = state.next_failure(op::ORGANIZATION_SNAPSHOT) {
            return Err(error);
        }
        // A handle the provider does not know is a 404, like a deleted group.
        if organization != state.group_handle {
            return Err(ProviderError::Http {
                operation: "organization_snapshot",
                status: 404,
            });
        }
        let active_members = state.members.clone();
        let pending_invitations = state
            .invitations
            .iter()
            .filter(|invitation| invitation.organization == organization && !invitation.accepted)
            .map(|invitation| {
                (
                    invitation.id.clone(),
                    PendingInvitation {
                        id: invitation.id.clone(),
                        login: Some(invitation.login.clone()),
                        email: invitation.email.clone(),
                    },
                )
            })
            .collect();
        let accepted_invitations = state
            .invitations
            .iter()
            .filter(|invitation| {
                invitation.accepted && unresolved_invitation_ids.contains(invitation.id.as_str())
            })
            .map(|invitation| {
                (
                    invitation.id.clone(),
                    AcceptedInvitation {
                        user_id: invitation.user_id.clone(),
                    },
                )
            })
            .collect();
        Ok(OrganizationSnapshot {
            organization_id: state.group_id.clone(),
            active_members,
            pending_invitations,
            accepted_invitations,
        })
    }

    async fn find_or_create_repository(
        &self,
        organization: &str,
        template_owner: &str,
        template_name: &str,
        repository_name: &str,
        expected_description: &str,
    ) -> Result<Repository, ProviderError> {
        let mut state = self.state();
        state.record_call(op::FIND_OR_CREATE_REPOSITORY, repository_name);
        if let Some(error) = state.next_failure(op::FIND_OR_CREATE_REPOSITORY) {
            return Err(error);
        }

        let repository = if let Some(existing) = state
            .repositories
            .iter()
            .find(|repository| {
                repository.organization == organization && repository.name == repository_name
            })
            .cloned()
        {
            existing
        } else {
            let Some(template) = state.template.as_ref().filter(|template| {
                template.owner == template_owner && template.name == template_name
            }) else {
                return Err(ProviderError::Semantic(
                    SemanticCode::RepositoryTemplateNotFound,
                ));
            };
            if !template.public {
                return Err(ProviderError::Semantic(
                    SemanticCode::RepositoryTemplateNotPublic,
                ));
            }
            if !template.is_template {
                return Err(ProviderError::Semantic(
                    SemanticCode::RepositoryTemplateNotEnabled,
                ));
            }
            let repository = FakeRepository {
                id: format!("fake-repository-{repository_name}"),
                name: repository_name.to_owned(),
                organization: organization.to_owned(),
                html_url: format!("https://fake.example/repos/{organization}/{repository_name}"),
                description: expected_description.to_owned(),
                template: Some((template_owner.to_owned(), template_name.to_owned())),
                has_content: template.has_content,
                collaborators: Vec::new(),
                pending_collaborators: Vec::new(),
            };
            state.repositories.push(repository.clone());
            repository
        };

        // Verify before returning: the worker's idempotency depends on an
        // unverified repository never being handed back, whether it was
        // just created or found.
        Self::verify_repository(
            &repository,
            template_owner,
            template_name,
            expected_description,
        )?;
        Ok(repository.into_provider())
    }

    async fn grant_maintain(
        &self,
        organization: &str,
        repository_name: &str,
        username: &str,
    ) -> Result<(), ProviderError> {
        let mut state = self.state();
        state.record_call(op::GRANT_MAINTAIN, repository_name);
        if let Some(error) = state.next_failure(op::GRANT_MAINTAIN) {
            return Err(error);
        }
        let Some(index) = state.repositories.iter().position(|repository| {
            repository.organization == organization && repository.name == repository_name
        }) else {
            return Err(ProviderError::Http {
                operation: "repository_collaborator",
                status: 404,
            });
        };
        if state.repositories[index]
            .collaborators
            .iter()
            .any(|granted| granted == username)
        {
            return Ok(());
        }
        if state.repositories[index]
            .pending_collaborators
            .iter()
            .any(|pending| pending == username)
        {
            return Err(ProviderError::Semantic(
                SemanticCode::RepositoryCollaboratorInvitationPending,
            ));
        }
        if state.members.values().any(|login| login == username) {
            state.repositories[index]
                .collaborators
                .push(username.to_owned());
            return Ok(());
        }
        state.repositories[index]
            .pending_collaborators
            .push(username.to_owned());
        Err(ProviderError::Semantic(
            SemanticCode::RepositoryCollaboratorInvitationPending,
        ))
    }
}

impl FakeRepository {
    fn into_provider(self) -> Repository {
        Repository {
            id: self.id,
            name: self.name,
            html_url: self.html_url,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::ExternalPlatform;

    #[tokio::test]
    async fn invitation_state_survives_a_restart_and_acceptance_is_identity_bound() {
        let fake = FakePlatform::new();
        let invitation = fake
            .invite_by_email("fake-group", "student@example.edu")
            .await
            .expect("invitation");
        assert!(matches!(
            fake.invite_by_email("fake-group", "student@example.edu")
                .await,
            Err(ProviderError::Semantic(
                SemanticCode::InvitationAlreadyExists
            ))
        ));

        fake.accept_all_invitations();
        let restarted = fake.restart();
        let snapshot = restarted
            .organization_snapshot("fake-group", &HashSet::from([invitation.id.as_str()]))
            .await
            .expect("snapshot");
        let accepted = snapshot
            .accepted_invitation(&invitation.id)
            .expect("accepted invitation");
        assert_eq!(
            snapshot.active_member_username(&accepted.user_id),
            invitation.login.as_deref()
        );
    }

    #[tokio::test]
    async fn repository_generation_and_collaborator_acceptance_are_idempotent() {
        let fake = FakePlatform::new();
        let first = fake
            .find_or_create_repository(
                "fake-group",
                "fake-templates",
                "fake-submission-template",
                "student",
                "marker",
            )
            .await
            .expect("repository");
        let second = fake
            .find_or_create_repository(
                "fake-group",
                "fake-templates",
                "fake-submission-template",
                "student",
                "marker",
            )
            .await
            .expect("same repository");
        assert_eq!(first.id, second.id);
        assert_eq!(first.name, second.name);
        assert_eq!(first.html_url, second.html_url);

        assert!(matches!(
            fake.grant_maintain("fake-group", "student", "student")
                .await,
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryCollaboratorInvitationPending
            ))
        ));
        fake.add_member("user-1", "student");
        fake.accept_repository_invitation("student", "student");
        fake.grant_maintain("fake-group", "student", "student")
            .await
            .expect("accepted collaborator");
    }

    #[tokio::test]
    async fn failures_are_bounded_and_rate_limits_pause_the_fake() {
        let fake = FakePlatform::new();
        fake.fail_next(
            op::INVITE_BY_EMAIL,
            ProviderError::Transport {
                operation: "invite",
            },
        );
        assert!(
            fake.invite_by_email("fake-group", "student@example.edu")
                .await
                .is_err()
        );
        fake.invite_by_email("fake-group", "student@example.edu")
            .await
            .expect("bounded failure has cleared");

        fake.fail_next(op::ORGANIZATION_SNAPSHOT, ProviderError::rate_limited(None));
        let _ = fake
            .organization_snapshot("fake-group", &HashSet::new())
            .await;
        assert!(fake.is_rate_limited());
    }
}
