use crate::{
    database,
    platform::{ExternalPlatform, ProviderError, SemanticCode},
};
use sqlx::PgPool;
use std::error::Error;
use uuid::Uuid;

/// The result of one invitation pass.
#[derive(Debug, Default)]
pub(crate) struct InvitationSummary {
    pub started: usize,
    pub failed: usize,
}

/// The invitation delivery method. The value is the same as the database
/// enum value.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum InvitationMethod {
    Email,
    ExternalUserId,
}

/// The result of one provider invitation step. The worker records the result
/// in a separate step. After a queue retry, the worker adopts an existing
/// invitation or confirms an existing membership.
enum InvitationOutcome {
    Member(String),
    Pending(String),
}

/// Prepare the provider effect for one invitation. Return the active member,
/// or the ID of the pending invitation. The worker records the result in a
/// separate step.
async fn prepare_invitation<P: ExternalPlatform>(
    platform: &P,
    data: &database::InvitationData,
    method: InvitationMethod,
    target: &str,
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

/// Process a limited number of PGMQ deliveries. A send failure keeps its
/// error class and gets a delayed retry. A database failure leaves the
/// delivery in the queue.
pub(crate) async fn invite_pending<P: ExternalPlatform>(
    database: &PgPool,
    platform: &P,
    offering_id: Option<Uuid>,
    profile_id: Option<Uuid>,
) -> Result<InvitationSummary, Box<dyn Error>> {
    let mut summary = InvitationSummary::default();
    for _ in 0..25 {
        if platform.is_rate_limited() {
            break;
        }
        let Some(job) =
            database::claim_invitation(database, platform.kind(), offering_id, profile_id).await?
        else {
            break;
        };
        let data = database::invitation_data(database, job.offering_id, job.profile_id).await?;
        let method = match job.invitation_method.as_str() {
            "external_user_id" => InvitationMethod::ExternalUserId,
            "email" => InvitationMethod::Email,
            _ => return Err("invalid_invitation_method".into()),
        };
        let result = if !platform.supports(&data.provider_kind, &data.provider_issuer) {
            Err(ProviderError::Semantic(
                SemanticCode::UnsupportedExternalProvider,
            ))
        } else if let Ok(target) = invitation_target(&data, method) {
            prepare_invitation(platform, &data, method, &target).await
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

/// Return the invitation target for one access record. The target is the
/// stable external user ID or a checked email address.
fn invitation_target(
    data: &database::InvitationData,
    method: InvitationMethod,
) -> Result<String, Box<dyn Error>> {
    match method {
        InvitationMethod::ExternalUserId => data
            .external_user_id
            .clone()
            .ok_or_else(|| "external_identity_missing".into()),
        InvitationMethod::Email => {
            let target = data
                .invitation_target
                .as_deref()
                .ok_or("invitation_email_missing")?;
            validate_email(
                target,
                data.email_domain_enforced,
                &data.email_domain_suffixes,
            )
        }
    }
}

/// Check an email invitation target. Remove outer spaces and convert the
/// address to lowercase. Return an error when the address is not valid or
/// when the offering does not allow its domain.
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
        return Err("email domain is not allowed for offering invitations".into());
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
