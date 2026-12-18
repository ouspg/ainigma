//! Test-only external provider state for the durability tests.
//!
//! [`FakePlatform`] implements the [`ExternalPlatform`] contract with
//! in-memory state. It models the provider rules that the durability policy
//! depends on:
//!
//! - An invitation is provider state. It survives a worker restart because
//!   the tests reuse the same state. A second send for the same identity
//!   returns [`SemanticCode::InvitationAlreadyExists`].
//! - Repository generation is idempotent. An existing private repository
//!   already maintained by the requested user is adopted unchanged;
//!   otherwise the fake verifies its marker, template, and content before it
//!   returns the repository. The real adapters must do the same.
//! - A collaborator grant for a non-member stays pending until the recipient
//!   accepts the repository invitation
//!   ([`SemanticCode::RepositoryCollaboratorInvitationPending`]).
//!
//! The tests use these controls:
//!
//! - `fail_next` and `fail_always` inject a failure for one operation.
//! - `reject_issuer` makes the fake refuse one provider instance. Use it to
//!   test the unsupported-provider paths.
//! - `race_next_invitation` simulates a competing invitation that appears
//!   between the pending lookup and the send.
//! - `accept_all_invitations`, `accept_repository_invitation`, `add_member`,
//!   and `set_group` change the provider state.
//!
//! The fake models only the provider rules that the worker depends on. It
//! does not model pagination, rate-limit headers, the audit log, SSO, or
//! pending membership states. The GitHub adapter unit tests own those
//! details.
//!
//! The fake never performs I/O. It is not part of the production
//! [`PlatformRegistry`](crate::providers::PlatformRegistry). The tests pass
//! the fake to the same workflow functions that the binary calls.

use crate::platform::{
    AcceptedInvitation, ExternalPlatform, OrganizationSnapshot, PendingInvitation, ProviderError,
    Repository, RepositoryAccess, RepositoryProvisioning, SemanticCode,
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

/// The repository ID that the fake returns for one repository name.
pub(super) fn fake_repository_id(name: &str) -> String {
    format!("fake-repository-{name}")
}

/// The repository URL that the fake returns for one organization and name.
pub(super) fn fake_repository_url(organization: &str, name: &str) -> String {
    format!("https://fake.example/repos/{organization}/{name}")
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

    /// Return `true` when a bounded injection has no calls left.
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
    next_repository_redirect: Option<String>,
    template: Option<Template>,
    failures: HashMap<&'static str, Failure>,
    calls: Vec<String>,
    rate_limited_until: Option<SystemTime>,
    /// A provider instance issuer this fake refuses to support, so tests can
    /// reach the worker's unsupported-provider paths.
    rejected_issuer: Option<String>,
    /// Logins or emails whose next pending lookup must miss an invitation that
    /// a competing operator creates at the same time (see
    /// [`FakePlatform::race_next_invitation`]).
    pending_races: Vec<String>,
    /// Members that an organization snapshot omits while a direct membership
    /// check still reports them. This models a page boundary that moves while
    /// the worker reads the member list.
    snapshot_omissions: Vec<String>,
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
            next_repository_redirect: None,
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
            rejected_issuer: None,
            pending_races: Vec::new(),
            snapshot_omissions: Vec::new(),
            sequence: 0,
        }
    }
}

impl State {
    /// Return the next deterministic invitation ID.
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

    /// Append one call to the call log.
    fn record_call(&mut self, operation: &str, target: &str) {
        self.calls.push(format!("{operation}:{target}"));
    }

    /// Return the injected failure for one operation. Remove an exhausted
    /// injection. A rate-limit failure also pauses the fake.
    fn next_failure(&mut self, operation: &'static str) -> Option<ProviderError> {
        if let Some(failure) = self.failures.get_mut(operation) {
            let error = failure.take();
            if self
                .failures
                .get(operation)
                .is_some_and(Failure::is_exhausted)
            {
                self.failures.remove(operation);
            }
            if let ProviderError::RateLimited { retry_at } = &error {
                let until = self.rate_limited_until.get_or_insert(*retry_at);
                if *retry_at > *until {
                    *until = *retry_at;
                }
            }
            return Some(error);
        }
        // Match the production cooldown: while a deadline is active, the
        // provider rejects every call until the deadline.
        self.rate_limited_until
            .filter(|until| *until > SystemTime::now())
            .map(|retry_at| ProviderError::RateLimited { retry_at })
    }
}

/// A handle to the fake provider. Cheap to clone; [`FakePlatform::restart`]
/// is the explicit "worker restart" over the same persistent state.
#[derive(Clone, Debug)]
pub(super) struct FakePlatform {
    state: Arc<Mutex<State>>,
}

impl FakePlatform {
    /// Create a fake for the provider kind `fake`.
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

    /// Return a new handle to the same provider state. Use this function to
    /// simulate a worker restart. The provider state (invitations, members,
    /// repositories, and the call log) survives. The injected failures and the
    /// rate-limit deadline also survive because the handle shares the state.
    /// A real worker restart clears its in-memory cooldown.
    pub(super) fn restart(&self) -> Self {
        self.clone()
    }

    /// Lock and return the provider state.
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

    /// Register a user and add the user as an organization member.
    pub(super) fn add_member(&self, user_id: &str, login: &str) {
        self.add_user(user_id, login);
        self.state()
            .members
            .insert(user_id.to_owned(), login.to_owned());
    }

    /// Remove every organization member. The users and the invitations stay.
    pub(super) fn remove_all_members(&self) {
        self.state().members.clear();
    }

    /// Seed a provider repository that predates worker provenance tracking.
    /// This is used to test adoption when the verified user already has
    /// maintain-level access and the repository must remain untouched.
    pub(super) fn seed_existing_repository(
        &self,
        organization: &str,
        name: &str,
        description: &str,
        has_content: bool,
        maintainer: &str,
    ) {
        self.state().repositories.push(FakeRepository {
            id: fake_repository_id(name),
            name: name.to_owned(),
            organization: organization.to_owned(),
            html_url: fake_repository_url(organization, name),
            description: description.to_owned(),
            template: None,
            has_content,
            collaborators: vec![maintainer.to_owned()],
            pending_collaborators: Vec::new(),
        });
    }

    /// Omit a member from organization snapshots only. A direct `active_member`
    /// check still reports the membership, as during page-number drift.
    pub(super) fn omit_from_snapshot(&self, user_id: &str) {
        self.state().snapshot_omissions.push(user_id.to_owned());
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

    /// Accept every pending invitation and add each recipient as a member.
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

    /// The recipient accepts a repository collaborator invitation. Panic when
    /// the repository does not exist: the setup of the test is then wrong.
    pub(super) fn accept_repository_invitation(&self, repository_name: &str, login: &str) {
        let mut state = self.state();
        let Some(repository) = state
            .repositories
            .iter_mut()
            .find(|repository| repository.name == repository_name)
        else {
            panic!("fake repository {repository_name} does not exist");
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

    /// Point the fake at a different group ID to simulate a mismatch.
    pub(super) fn set_group_id(&self, group_id: &str) {
        self.state().group_id = group_id.to_owned();
    }

    /// Replace the template that the fake generates repositories from.
    pub(super) fn set_template(&self, owner: &str, name: &str) {
        self.state().template = Some(Template {
            owner: owner.to_owned(),
            name: name.to_owned(),
            public: true,
            is_template: true,
            has_content: true,
        });
    }

    /// Refuse to support one provider instance issuer, as an adapter that
    /// only handles selected configured instances would.
    pub(super) fn reject_issuer(&self, issuer: &str) {
        self.state().rejected_issuer = Some(issuer.to_owned());
    }

    /// Simulate a competing operator creating an invitation between the
    /// worker's pending lookup and its send: the next lookup for this login or
    /// email misses the invitation, which then exists for the send attempt.
    pub(super) fn race_next_invitation(&self, login_or_email: &str) {
        self.state().pending_races.push(login_or_email.to_owned());
    }

    // --- failure injection ---

    /// Resolve the next requested name to a different provider repository.
    pub(super) fn redirect_next_repository(&self, name: &str) {
        self.state().next_repository_redirect = Some(name.to_owned());
    }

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

    /// Count the calls whose name starts with the operation name.
    pub(super) fn call_count(&self, operation: &str) -> u32 {
        self.state()
            .calls
            .iter()
            .filter(|call| call.starts_with(operation))
            .count() as u32
    }

    /// Return the call log as `operation:target` strings.
    pub(super) fn calls(&self) -> Vec<String> {
        self.state().calls.clone()
    }

    /// Return `true` when a repository with this name exists.
    pub(super) fn has_repository(&self, name: &str) -> bool {
        self.state()
            .repositories
            .iter()
            .any(|repository| repository.name == name)
    }

    /// The number of repositories in the provider state.
    pub(super) fn repository_count(&self) -> usize {
        self.state().repositories.len()
    }

    /// The number of invitations in the provider state.
    pub(super) fn invitation_count(&self) -> usize {
        self.state().invitations.len()
    }

    /// The IDs of all provider invitations, in creation order.
    pub(super) fn invitation_ids(&self) -> Vec<String> {
        self.state()
            .invitations
            .iter()
            .map(|invitation| invitation.id.clone())
            .collect()
    }

    /// Return `true` while the rate-limit deadline is active.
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

    fn supports(&self, provider_kind: &str, provider_issuer: &str) -> bool {
        self.state().kind == provider_kind
            && self.state().rejected_issuer.as_deref() != Some(provider_issuer)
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
        // The real adapter resolves the stored user ID first. An unknown ID is
        // an HTTP 404, not an absent member.
        if !state.users.contains_key(user_id) {
            return Err(ProviderError::Http {
                operation: "lookup_github_user",
                status: 404,
            });
        }
        // A handle the fake does not know is an unknown organization, like a
        // deleted group. The real membership lookup then returns 404, which
        // the adapter maps to an empty result.
        if organization != state.group_handle {
            return Ok(None);
        }
        // The real adapter treats a missing membership as an empty result and
        // verifies the returned group ID.
        let Some(login) = state.members.get(user_id).cloned() else {
            return Ok(None);
        };
        if group_id != state.group_id {
            return Err(ProviderError::InvalidResponse {
                operation: "lookup_github_membership",
            });
        }
        Ok(Some(login))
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
        // Simulate a competing invitation created at the same time as this
        // lookup: the lookup observes an empty page, while the following send
        // observes the invitation already exists. The invitation is seeded
        // now so the send's duplicate check and the worker's fallback lookup
        // both see real provider state.
        let raced = state.pending_races.iter().position(|candidate| {
            Some(candidate.as_str()) == username || Some(candidate.as_str()) == email
        });
        if let Some(index) = raced {
            let key = state.pending_races.remove(index);
            if Some(key.as_str()) == username {
                let user_id = state
                    .users
                    .iter()
                    .find(|(_, login)| login.as_str() == key)
                    .map(|(user_id, _)| user_id.clone());
                if let Some(user_id) = user_id {
                    let id = state.next_invitation_id();
                    state.invitations.push(Invitation {
                        id,
                        organization: organization.to_owned(),
                        email: None,
                        user_id,
                        login: key,
                        accepted: false,
                    });
                }
            } else {
                let (user_id, login) = state.identity_for_email(&key);
                let id = state.next_invitation_id();
                state.invitations.push(Invitation {
                    id,
                    organization: organization.to_owned(),
                    email: Some(key),
                    user_id,
                    login,
                    accepted: false,
                });
            }
            return Ok(None);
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
                // Like GitHub, an email invitation has no account login yet.
                login: invitation.email.is_none().then(|| invitation.login.clone()),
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
            // Like GitHub, an email invitation has no account login yet.
            login: None,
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
                operation: "lookup_github_organization",
                status: 404,
            });
        }
        let active_members = state
            .members
            .iter()
            .filter(|(user_id, _)| {
                !state
                    .snapshot_omissions
                    .iter()
                    .any(|omitted| omitted == *user_id)
            })
            .map(|(user_id, login)| (user_id.to_string(), login.to_string()))
            .collect();
        let pending_invitations = state
            .invitations
            .iter()
            .filter(|invitation| invitation.organization == organization && !invitation.accepted)
            .map(|invitation| {
                (
                    invitation.id.clone(),
                    PendingInvitation {
                        id: invitation.id.clone(),
                        // Like GitHub, an email invitation has no account login
                        // yet.
                        login: invitation.email.is_none().then(|| invitation.login.clone()),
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
        maintainer_user_id: &str,
    ) -> Result<RepositoryProvisioning, ProviderError> {
        let mut state = self.state();
        state.record_call(op::FIND_OR_CREATE_REPOSITORY, repository_name);
        if let Some(error) = state.next_failure(op::FIND_OR_CREATE_REPOSITORY) {
            return Err(error);
        }

        let redirect = state.next_repository_redirect.take();
        let repository_name = redirect.as_deref().unwrap_or(repository_name);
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
                id: fake_repository_id(repository_name),
                name: repository_name.to_owned(),
                organization: organization.to_owned(),
                html_url: fake_repository_url(organization, repository_name),
                description: expected_description.to_owned(),
                template: Some((template_owner.to_owned(), template_name.to_owned())),
                has_content: template.has_content,
                collaborators: Vec::new(),
                pending_collaborators: Vec::new(),
            };
            state.repositories.push(repository.clone());
            repository
        };

        if state.users.get(maintainer_user_id).is_some_and(|username| {
            repository
                .collaborators
                .iter()
                .any(|collaborator| collaborator == username)
        }) {
            return Ok(RepositoryProvisioning {
                repository: repository.into_provider(),
                access: RepositoryAccess::AlreadyMaintained,
            });
        }

        // Verify before returning: the worker's idempotency depends on an
        // unverified repository never being handed back, whether it was
        // just created or found.
        Self::verify_repository(
            &repository,
            template_owner,
            template_name,
            expected_description,
        )?;
        Ok(RepositoryProvisioning {
            repository: repository.into_provider(),
            access: RepositoryAccess::GrantRequired,
        })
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
    /// Convert the repository to the platform contract type.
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
        assert_eq!(invitation.login, None, "an email invitation has no login");
        assert_eq!(invitation.email.as_deref(), Some("student@example.edu"));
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
            Some("student"),
            "acceptance is bound to the invited identity"
        );
    }

    #[tokio::test]
    async fn repository_generation_and_collaborator_acceptance_are_idempotent() {
        let fake = FakePlatform::new();
        fake.add_user("student-id", "student");
        let first = fake
            .find_or_create_repository(
                "fake-group",
                "fake-templates",
                "fake-submission-template",
                "student",
                "marker",
                "student-id",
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
                "student-id",
            )
            .await
            .expect("same repository");
        assert_eq!(first.repository.id, second.repository.id);
        assert_eq!(first.repository.name, second.repository.name);
        assert_eq!(first.repository.html_url, second.repository.html_url);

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
    async fn existing_repository_already_maintained_by_user_is_adopted_unchanged() {
        let fake = FakePlatform::new();
        fake.add_user("student-id", "student");
        fake.seed_existing_repository("fake-group", "student", "operator-owned", false, "student");

        let provisioning = fake
            .find_or_create_repository(
                "fake-group",
                "fake-templates",
                "fake-submission-template",
                "student",
                "worker-marker",
                "student-id",
            )
            .await
            .expect("maintained repository should be adopted");

        assert_eq!(provisioning.access, RepositoryAccess::AlreadyMaintained);
        assert_eq!(provisioning.repository.name, "student");
        assert_eq!(
            provisioning.repository.html_url,
            fake_repository_url("fake-group", "student")
        );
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

    #[tokio::test]
    async fn a_raced_invitation_is_missed_by_the_lookup_and_exists_for_the_send() {
        let fake = FakePlatform::new();
        fake.add_user("7", "racer");
        fake.race_next_invitation("racer");

        assert!(
            fake.find_pending_invitation("fake-group", Some("racer"), None)
                .await
                .expect("lookup")
                .is_none(),
            "the racing invitation is invisible to this lookup"
        );
        assert!(matches!(
            fake.invite_by_user_id("fake-group", "7").await,
            Err(ProviderError::Semantic(
                SemanticCode::InvitationAlreadyExists
            ))
        ));
        assert!(
            fake.find_pending_invitation("fake-group", Some("racer"), None)
                .await
                .expect("fallback lookup")
                .is_some(),
            "the invitation is visible to the fallback lookup"
        );
        assert_eq!(fake.invitation_count(), 1, "no duplicate invitation");
    }

    #[test]
    fn a_rejected_issuer_is_not_supported() {
        let fake = FakePlatform::new();
        assert!(fake.supports("fake", "fake-issuer"));
        assert!(!fake.supports("other", "fake-issuer"));

        fake.reject_issuer("fake-issuer");
        assert!(!fake.supports("fake", "fake-issuer"));
    }
}
