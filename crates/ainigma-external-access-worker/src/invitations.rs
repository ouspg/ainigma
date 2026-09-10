use crate::{
    database,
    platform::{ExternalPlatform, ProviderError, SemanticCode},
};
use clap::ValueEnum;
use sqlx::PgPool;
use std::error::Error;
use uuid::Uuid;

/// The result of one invitation pass.
#[derive(Debug, Default)]
pub(crate) struct InvitationSummary {
    pub started: usize,
    pub failed: usize,
}

/// The invitation delivery method. The value matches the database enum.
#[derive(Clone, Copy, Debug, PartialEq, Eq, ValueEnum)]
pub(crate) enum InvitationMethod {
    Email,
    ExternalUserId,
}
impl InvitationMethod {
    /// The database enum value.
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            Self::Email => "email",
            Self::ExternalUserId => "external_user_id",
        }
    }
}

/// Provider effects are prepared separately from recording their outcome. A
/// queue retry adopts existing invitations or confirms existing membership.
enum InvitationOutcome {
    Member(String),
    Pending(String),
}

/// Prepare a provider effect for one invitation. Return the active member or
/// the pending invitation ID. The worker records the outcome separately.
async fn prepare_invitation<P: ExternalPlatform>(
    platform: &P,
    data: &database::InvitationData,
    method: InvitationMethod,
    target: &str,
    adopt_only: bool,
) -> Result<InvitationOutcome, ProviderError> {
    let login = if method == InvitationMethod::ExternalUserId {
        if let Some(login) = platform
            .active_member(&data.external_group_handle, &data.external_group_id, target)
            .await?
        {
            return Ok(InvitationOutcome::Member(login));
        }
        Some(platform.user_login_by_id(target).await?)
    } else {
        None
    };
    let email = (method == InvitationMethod::Email).then_some(target);
    if let Some(pending) = platform
        .find_pending_invitation(&data.external_group_handle, login.as_deref(), email)
        .await?
    {
        return Ok(InvitationOutcome::Pending(pending.id));
    }
    if adopt_only {
        return Err(ProviderError::Semantic(
            SemanticCode::PendingInvitationNotFound,
        ));
    }
    let sent = match method {
        InvitationMethod::Email => {
            platform
                .invite_by_email(&data.external_group_handle, target)
                .await
        }
        InvitationMethod::ExternalUserId => {
            platform
                .invite_by_user_id(&data.external_group_handle, target)
                .await
        }
    };
    match sent {
        Ok(invitation) => Ok(InvitationOutcome::Pending(invitation.id)),
        Err(ProviderError::Semantic(SemanticCode::InvitationAlreadyExists)) => {
            // Another worker/operator may have sent it since our first lookup.
            platform
                .find_pending_invitation(&data.external_group_handle, login.as_deref(), email)
                .await?
                .map(|invitation| InvitationOutcome::Pending(invitation.id))
                .ok_or(ProviderError::Semantic(
                    SemanticCode::PendingInvitationNotFound,
                ))
        }
        Err(error) => Err(error),
    }
}

/// Record a manually sent invitation that already exists at the provider.
/// This function never sends an invitation.
pub(crate) async fn mark_invited_with_email<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Uuid,
    profile_id: Uuid,
    method: InvitationMethod,
    email: Option<&str>,
) -> Result<(), Box<dyn Error>> {
    invite_manually(
        database, platform, course_id, profile_id, method, email, true,
    )
    .await
}

/// Send one idempotent invitation for one access record, or adopt an existing
/// invitation.
pub(crate) async fn invite_one_with_email<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Uuid,
    profile_id: Uuid,
    method: InvitationMethod,
    email: Option<&str>,
) -> Result<(), Box<dyn Error>> {
    invite_manually(
        database, platform, course_id, profile_id, method, email, false,
    )
    .await
}

/// Run the shared manual invitation flow. `adopt_only` rejects a missing
/// provider invitation instead of sending one.
async fn invite_manually<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Uuid,
    profile_id: Uuid,
    method: InvitationMethod,
    email: Option<&str>,
    adopt_only: bool,
) -> Result<(), Box<dyn Error>> {
    let data = database::invitation_data(database, course_id, profile_id).await?;
    if !platform.supports(&data.provider_kind, &data.provider_issuer) {
        return Err("unsupported_external_provider".into());
    }
    if data.state == "active" {
        return Ok(());
    }
    let target = invitation_target(&data, method, email)?;
    match prepare_invitation(platform, &data, method, &target, adopt_only).await? {
        InvitationOutcome::Member(login) => {
            database::confirm_access(
                database,
                course_id,
                profile_id,
                &data.external_group_id,
                &data.external_group_handle,
                data.external_invitation_id.as_deref(),
                &target,
                &login,
            )
            .await?
        }
        InvitationOutcome::Pending(id) => {
            database::record_invitation(
                database,
                course_id,
                profile_id,
                method.as_str(),
                &target,
                &id,
            )
            .await?
        }
    }
    Ok(())
}

/// Process bounded PGMQ deliveries. Sending failures retain their classification
/// and receive bounded delayed retries; database failures leave delivery pending.
pub(crate) async fn invite_pending<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    course_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<InvitationSummary, Box<dyn Error>> {
    let mut summary = InvitationSummary::default();
    for _ in 0..25 {
        if platform.is_rate_limited() {
            break;
        }
        let Some(job) =
            database::claim_invitation(database, platform.kind(), course_id, profile_id).await?
        else {
            break;
        };
        let data = database::invitation_data(database, job.course_id, job.profile_id).await?;
        let method = match job.invitation_method.as_str() {
            "external_user_id" => InvitationMethod::ExternalUserId,
            "email" => InvitationMethod::Email,
            _ => return Err("invalid_invitation_method".into()),
        };
        let result = if !platform.supports(&data.provider_kind, &data.provider_issuer) {
            Err(ProviderError::Semantic(
                SemanticCode::UnsupportedExternalProvider,
            ))
        } else if let Ok(target) = invitation_target(&data, method, None) {
            prepare_invitation(platform, &data, method, &target, false).await
        } else {
            Err(ProviderError::Semantic(
                SemanticCode::InvalidInvitationTarget,
            ))
        };
        let (invitation, login, error) = match result {
            Ok(InvitationOutcome::Member(login)) => (None, Some(login), None),
            Ok(InvitationOutcome::Pending(id)) => (Some(id), None, None),
            Err(error) => (None, None, Some(error)),
        };
        database::complete_invitation(
            database,
            &job,
            invitation.as_deref(),
            login.as_deref(),
            error.as_ref(),
        )
        .await?;
        if error.is_some() {
            summary.failed += 1;
        } else {
            summary.started += 1;
        }
    }
    Ok(summary)
}

/// Return the invitation target for one access record: the stable external
/// user ID or a validated email address.
fn invitation_target(
    data: &database::InvitationData,
    method: InvitationMethod,
    email: Option<&str>,
) -> Result<String, Box<dyn Error>> {
    match method {
        InvitationMethod::ExternalUserId => data
            .external_user_id
            .clone()
            .ok_or_else(|| "external_identity_missing".into()),
        InvitationMethod::Email => {
            let target = email
                .or(data.invitation_target.as_deref())
                .or(data.external_email.as_deref())
                .ok_or("invitation_email_missing")?;
            validate_email(
                target,
                data.email_domain_enforced,
                &data.email_domain_suffixes,
            )
        }
    }
}

/// Normalize and validate an email invitation target. Return an error when the
/// address is malformed or when the course does not allow its domain.
fn validate_email(
    email: &str,
    domain_enforced: bool,
    allowed_domain_suffixes: &[String],
) -> Result<String, Box<dyn Error>> {
    let normalized = email.trim().to_ascii_lowercase();
    if normalized.is_empty() || normalized.len() > 254 {
        return Err("email must contain between 1 and 254 characters".into());
    }

    let Some((local, domain)) = normalized.rsplit_once('@') else {
        return Err("email must contain one @ character".into());
    };
    if local.is_empty()
        || local.contains('@')
        || local.starts_with('.')
        || local.ends_with('.')
        || local.contains("..")
        || local
            .chars()
            .any(|character| character.is_ascii_whitespace() || character.is_control())
    {
        return Err("email local part is invalid".into());
    }
    if domain.starts_with('.')
        || domain.ends_with('.')
        || domain.contains("..")
        || domain.split('.').any(str::is_empty)
    {
        return Err("email domain is invalid".into());
    }
    if domain_enforced
        && !allowed_domain_suffixes
            .iter()
            .any(|allowed| domain == allowed || domain.ends_with(&format!(".{allowed}")))
    {
        return Err("email domain is not allowed for course invitations".into());
    }

    Ok(normalized)
}

#[cfg(test)]
mod tests {
    use super::validate_email;

    /// The allowed domains that the email tests use.
    fn oulu_domains() -> Vec<String> {
        ["oulu.fi", "student.oulu.fi"]
            .into_iter()
            .map(str::to_owned)
            .collect()
    }

    #[test]
    fn accepts_allowed_domains_and_normalizes_case() {
        assert_eq!(
            validate_email("Person@Student.Oulu.fi", true, &oulu_domains()).unwrap(),
            "person@student.oulu.fi"
        );
        assert!(validate_email("person@oulu.fi", true, &oulu_domains()).is_ok());
        assert!(validate_email("person@dept.student.oulu.fi", true, &oulu_domains()).is_ok());
    }

    #[test]
    fn rejects_other_domains_and_malformed_addresses() {
        assert!(validate_email("person@example.com", true, &oulu_domains()).is_err());
        assert!(validate_email("person@notoulu.fi", true, &oulu_domains()).is_err());
        assert!(validate_email("person@oulu.fishing", true, &oulu_domains()).is_err());
        assert!(validate_email("person@dept..oulu.fi", true, &oulu_domains()).is_err());
        assert!(validate_email("person@sub.oulu.fi", true, &oulu_domains()).is_ok());
        assert!(validate_email("person..name@student.oulu.fi", true, &oulu_domains()).is_err());
    }

    #[test]
    fn uses_configured_domains_and_can_disable_enforcement() {
        let domains = vec!["example.edu".to_owned()];
        assert!(validate_email("person@dept.example.edu", true, &domains).is_ok());
        assert!(validate_email("person@oulu.fi", true, &domains).is_err());
        assert!(validate_email("person@anywhere.invalid", false, &[]).is_ok());
        assert!(validate_email("person@anywhere.invalid", true, &[]).is_err());
    }
}
