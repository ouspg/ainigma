use crate::platform::{PendingInvitation, ProviderError, Repository, SemanticCode};
use serde::{Deserialize, Serialize};

/// A provider user with the stable ID and the current login.
#[derive(Debug, Deserialize)]
pub(crate) struct User {
    pub id: i64,
    pub login: String,
}

/// A pending GitHub organization invitation.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubPendingInvitation {
    id: NumericOrString,
    login: Option<String>,
    email: Option<String>,
}

impl GithubPendingInvitation {
    /// Convert to the platform contract type.
    pub(crate) fn into_platform(self) -> PendingInvitation {
        PendingInvitation {
            id: self.id.into_string(),
            login: self.login,
            email: self.email,
        }
    }
}

/// A GitHub repository response.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubRepository {
    id: NumericOrString,
    pub(crate) name: String,
    html_url: String,
    private: bool,
    description: Option<String>,
    template_repository: Option<GithubRepositoryTemplateSource>,
}

/// The template source in a repository response.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubRepositoryTemplateSource {
    pub full_name: String,
}

/// The effective repository role for one GitHub user. GitHub's legacy
/// `permission` field maps a `maintain` role to `write`, so the worker uses
/// `role_name` when deciding whether an existing repository can be adopted.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubRepositoryPermission {
    permission: Option<String>,
    role_name: Option<String>,
}

impl GithubRepositoryPermission {
    /// Return whether the user has maintain-level or stronger access.
    pub(crate) fn has_maintain_access(&self) -> bool {
        self.permission
            .as_deref()
            .is_some_and(|permission| permission.eq_ignore_ascii_case("admin"))
            || self.role_name.as_deref().is_some_and(|role| {
                role.eq_ignore_ascii_case("maintain") || role.eq_ignore_ascii_case("admin")
            })
    }
}

/// The template fields that the worker must verify before generation.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubTemplateRepository {
    private: bool,
    is_template: bool,
    visibility: Option<String>,
}

/// A template must be public and enabled as a template; otherwise a
/// repository cannot be generated from it.
pub(crate) fn validate_public_template(
    template: &GithubTemplateRepository,
) -> Result<(), ProviderError> {
    if template.private || template.visibility.as_deref() != Some("public") {
        return Err(ProviderError::Semantic(
            SemanticCode::RepositoryTemplateNotPublic,
        ));
    }
    if !template.is_template {
        return Err(ProviderError::Semantic(
            SemanticCode::RepositoryTemplateNotEnabled,
        ));
    }
    Ok(())
}

impl GithubRepository {
    /// Whether the repository is private.
    pub(crate) fn is_private(&self) -> bool {
        self.private
    }

    /// Verify that an existing repository is one this worker generated: it
    /// must be private, carry our marker, and trace back to the expected
    /// template.
    pub(crate) fn validate(
        &self,
        template_owner: &str,
        template_name: &str,
        expected_description: &str,
    ) -> Result<(), ProviderError> {
        if !self.private || self.description.as_deref() != Some(expected_description) {
            return Err(ProviderError::Semantic(
                SemanticCode::RepositoryNameCollision,
            ));
        }

        let expected_template = format!("{template_owner}/{template_name}");
        let Some(template) = &self.template_repository else {
            // Do not log the repository name. It contains the provider handle.
            tracing::warn!(
                expected_template,
                "GitHub repository response does not include template provenance"
            );
            return Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateProvenanceUnavailable,
            ));
        };
        if !template.full_name.eq_ignore_ascii_case(&expected_template) {
            // Do not log the repository name. It contains the provider handle.
            tracing::warn!(
                expected_template,
                actual_template = template.full_name,
                "GitHub repository was generated from an unexpected template"
            );
            return Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateMismatch,
            ));
        }

        Ok(())
    }

    /// Convert to the platform contract type.
    pub(crate) fn into_platform(self) -> Repository {
        Repository {
            id: self.id.into_string(),
            name: self.name,
            html_url: self.html_url,
        }
    }
}

/// A GitHub organization response.
#[derive(Debug, Deserialize)]
pub(crate) struct Organization {
    pub id: i64,
}

/// A GitHub ID. The API returns a number or a string.
#[derive(Debug, Deserialize)]
#[serde(untagged)]
pub(crate) enum NumericOrString {
    Number(i64),
    String(String),
}

impl NumericOrString {
    /// The ID as an owned string, moving the value when it is already a
    /// string.
    pub(crate) fn into_string(self) -> String {
        match self {
            Self::Number(value) => value.to_string(),
            Self::String(value) => value,
        }
    }

    /// The ID as a string, borrowing when the value is already a string.
    pub(crate) fn as_cow(&self) -> std::borrow::Cow<'_, str> {
        match self {
            Self::Number(value) => std::borrow::Cow::Owned(value.to_string()),
            Self::String(value) => std::borrow::Cow::Borrowed(value),
        }
    }
}

/// One GitHub audit-log entry for an organization membership change.
#[derive(Debug, Deserialize)]
pub(crate) struct AuditLogEntry {
    pub action: String,
    pub invitation_id: Option<NumericOrString>,
    pub user_id: Option<NumericOrString>,
}

/// The request body for a collaborator grant.
#[derive(Debug, Serialize)]
pub(crate) struct CollaboratorPermission {
    pub(crate) permission: &'static str,
}

/// A GitHub error response body.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubErrorBody {
    message: Option<String>,
    errors: Option<Vec<GithubErrorDetail>>,
}

/// One error detail in a GitHub error response.
#[derive(Debug, Deserialize)]
pub(crate) struct GithubErrorDetail {
    code: Option<String>,
    message: Option<String>,
}

impl GithubErrorBody {
    /// GitHub flags an already-sent invitation with the `already_exists`
    /// validation code (or an "already" message).
    pub(crate) fn is_already_exists(&self) -> bool {
        self.errors
            .iter()
            .flatten()
            .any(|error| error.code.as_deref() == Some("already_exists"))
            || self
                .message
                .as_deref()
                .is_some_and(|message| message.to_ascii_lowercase().contains("already"))
    }

    /// GitHub flags a repository name conflict in the message
    /// ("name already exists on this account").
    pub(crate) fn is_name_conflict(&self) -> bool {
        self.message
            .as_deref()
            .into_iter()
            .chain(
                self.errors
                    .iter()
                    .flatten()
                    .filter_map(|error| error.message.as_deref()),
            )
            .any(|message| message.to_ascii_lowercase().contains("already exists"))
    }
}

#[cfg(test)]
mod tests {
    use super::{
        GithubErrorBody, GithubPendingInvitation, GithubRepository, GithubRepositoryPermission,
        GithubTemplateRepository, validate_public_template,
    };
    use crate::platform::{ProviderError, SemanticCode};

    #[test]
    fn classifies_github_error_bodies() {
        let already: GithubErrorBody = serde_json::from_str(
            r#"{"message":"Validation Failed","errors":[{"resource":"Invitation","field":"email","code":"already_exists"}]}"#,
        )
        .expect("GitHub error body should decode");
        assert!(already.is_already_exists());

        let invalid: GithubErrorBody = serde_json::from_str(
            r#"{"message":"Validation Failed","errors":[{"code":"invalid"}]}"#,
        )
        .expect("GitHub error body should decode");
        assert!(!invalid.is_already_exists());
        assert!(!invalid.is_name_conflict());

        let conflict: GithubErrorBody =
            serde_json::from_str(r#"{"message":"name already exists on this account"}"#)
                .expect("GitHub error body should decode");
        assert!(conflict.is_name_conflict());
    }

    #[test]
    fn decodes_pending_organization_invitation_shape() {
        let invitation = serde_json::from_str::<GithubPendingInvitation>(
            r#"{"id":123,"login":null,"email":"student@example.com","role":"direct_member"}"#,
        )
        .expect("GitHub pending invitation should decode")
        .into_platform();

        assert_eq!(invitation.id, "123");
        assert_eq!(invitation.login, None);
        assert_eq!(invitation.email.as_deref(), Some("student@example.com"));
    }

    #[test]
    fn validates_repository_template_provenance() {
        let matching = serde_json::from_str::<GithubRepository>(
            r#"{
                "id": 123,
                "name": "submissions-example",
                "html_url": "https://github.com/example/submissions-example",
                "private": true,
                "description": "expected description",
                "template_repository": {"full_name": "ouspg/SoftwareHardwareSec-template"}
            }"#,
        )
        .expect("repository response should decode");
        assert_eq!(
            matching.validate(
                "ouspg",
                "SoftwareHardwareSec-template",
                "expected description"
            ),
            Ok(())
        );

        let missing = serde_json::from_str::<GithubRepository>(
            r#"{
                "id": 123,
                "name": "submissions-example",
                "html_url": "https://github.com/example/submissions-example",
                "private": true,
                "description": "expected description"
            }"#,
        )
        .expect("repository response without provenance should decode");
        assert_eq!(
            missing.validate(
                "ouspg",
                "SoftwareHardwareSec-template",
                "expected description"
            ),
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateProvenanceUnavailable
            ))
        );

        let different = serde_json::from_str::<GithubRepository>(
            r#"{
                "id": 123,
                "name": "submissions-example",
                "html_url": "https://github.com/example/submissions-example",
                "private": true,
                "description": "expected description",
                "template_repository": {"full_name": "other/template"}
            }"#,
        )
        .expect("repository response should decode");
        assert_eq!(
            different.validate(
                "ouspg",
                "SoftwareHardwareSec-template",
                "expected description"
            ),
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateMismatch
            ))
        );
    }

    #[test]
    fn recognizes_maintain_or_admin_repository_roles() {
        let maintain = serde_json::from_str::<GithubRepositoryPermission>(
            r#"{"permission":"write","role_name":"maintain"}"#,
        )
        .expect("maintainer permission should decode");
        assert!(maintain.has_maintain_access());

        let admin = serde_json::from_str::<GithubRepositoryPermission>(
            r#"{"permission":"admin","role_name":"admin"}"#,
        )
        .expect("admin permission should decode");
        assert!(admin.has_maintain_access());

        let write = serde_json::from_str::<GithubRepositoryPermission>(
            r#"{"permission":"write","role_name":"write"}"#,
        )
        .expect("write permission should decode");
        assert!(!write.has_maintain_access());
    }

    #[test]
    fn accepts_only_public_template_repositories() {
        let public_template = GithubTemplateRepository {
            private: false,
            is_template: true,
            visibility: Some("public".to_owned()),
        };
        assert_eq!(validate_public_template(&public_template), Ok(()));

        let private_template = GithubTemplateRepository {
            private: true,
            is_template: true,
            visibility: Some("private".to_owned()),
        };
        assert_eq!(
            validate_public_template(&private_template),
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateNotPublic
            ))
        );

        let internal_template = GithubTemplateRepository {
            private: false,
            is_template: true,
            visibility: Some("internal".to_owned()),
        };
        assert_eq!(
            validate_public_template(&internal_template),
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateNotPublic
            ))
        );

        let ordinary_repository = GithubTemplateRepository {
            private: false,
            is_template: false,
            visibility: Some("public".to_owned()),
        };
        assert_eq!(
            validate_public_template(&ordinary_repository),
            Err(ProviderError::Semantic(
                SemanticCode::RepositoryTemplateNotEnabled
            ))
        );
    }
}
