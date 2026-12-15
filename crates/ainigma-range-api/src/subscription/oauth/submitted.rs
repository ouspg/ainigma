//! Manual submission by the authenticated owner. No filesystem or environment
//! sources. Both JWTs must be signed by the pinned issuer for the same subject.
use jsonwebtoken::jwk::JwkSet;
use serde::Deserialize;
use time::{
    Date, OffsetDateTime, PrimitiveDateTime,
    format_description::well_known::{Iso8601, Rfc2822, Rfc3339},
};

use super::{
    Access, AccessError, Credentials, Error, Grant, ISSUER, JsonObject, MAX_TOKEN, Provider,
    RESOURCE, StatusCode, codex_client, failed_exchange, identity, jwt, offline, opaque, present,
    request_bytes, signed, valid_registration, valid_scopes,
};
use crate::connection::CodexAuth;

struct AccessClaims {
    account: Option<String>,
    scopes: Vec<String>,
    expires_at: u64,
}

// Refresh metadata never overrides the signed access token's expiry.
fn refresh_time(value: &str) -> bool {
    value.len() <= 64
        && (OffsetDateTime::parse(value, &Rfc3339).is_ok()
            || OffsetDateTime::parse(value, &Rfc2822).is_ok()
            || PrimitiveDateTime::parse(value, &Iso8601::DEFAULT).is_ok()
            || Date::parse(value, &Iso8601::DEFAULT).is_ok())
}

fn account_id(value: &str) -> bool {
    (1..=255).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
}

fn verified_access(
    token: &str,
    keys: &JwkSet,
    client: &str,
    subject: &str,
    allow_expired: bool,
) -> Option<AccessClaims> {
    let claims = signed(token, keys, RESOURCE, allow_expired)?;
    if claims.client_id.as_deref() != Some(client) || claims.sub != subject {
        return None;
    }
    let scopes = match claims.scope {
        Some(value) => value.split(' ').map(str::to_owned).collect(),
        None => claims.scp?,
    };
    let account = claims.auth.and_then(|object| object.0.chatgpt_account_id);
    if !valid_scopes(&scopes)
        || account
            .as_deref()
            .is_some_and(|id| !opaque(id, 255) || (codex_client(client) && !account_id(id)))
        || (codex_client(client) && account.is_none())
    {
        return None;
    }
    Some(AccessClaims {
        account,
        scopes,
        expires_at: claims.exp.checked_mul(1000)?,
    })
}

impl Provider {
    pub(crate) async fn import(&self, auth: CodexAuth) -> Result<Credentials, Error> {
        if serde_json::to_vec(&auth)
            .map_err(|_| Error::InvalidInput)?
            .len()
            > 12 * 1024
            || auth.auth_mode != "chatgpt"
            || auth
                .openai_api_key
                .as_ref()
                .is_some_and(|key| key.encode_utf16().count() > 4096)
            || !refresh_time(&auth.last_refresh)
        {
            return Err(Error::InvalidInput);
        }
        let tokens = auth.tokens;
        let client_id = tokens.oauth_provenance.client_id;
        if tokens.oauth_provenance.issuer != ISSUER
            || !valid_registration(&client_id)
            || !jwt(&tokens.access_token)
            || !jwt(&tokens.id_token)
            || !opaque(&tokens.refresh_token, MAX_TOKEN)
            || !opaque(&tokens.account_id, 255)
            || tokens
                .login_owner_id
                .as_deref()
                .is_some_and(|id| !opaque(id, 255))
        {
            return Err(Error::InvalidInput);
        }
        let keys = self.keys(&tokens.id_token).await?;
        let subject =
            identity(&tokens.id_token, &keys, &client_id, None, true).ok_or(Error::InvalidInput)?;
        let keys = self.keys(&tokens.access_token).await?;
        let access = verified_access(&tokens.access_token, &keys, &client_id, &subject, true)
            .ok_or(Error::InvalidInput)?;
        if access
            .account
            .is_some_and(|account| account != tokens.account_id)
        {
            return Err(Error::InvalidInput);
        }
        let result = Credentials {
            client_id,
            subject,
            access_token: tokens.access_token,
            refresh_token: tokens.refresh_token,
            id_token: tokens.id_token,
            expires_at: access.expires_at,
            scopes: access.scopes,
        };
        result.valid().then_some(result).ok_or(Error::InvalidInput)
    }
}

#[derive(Deserialize)]
struct Rotated {
    access_token: String,
    #[serde(default, deserialize_with = "present")]
    token_type: Option<String>,
    #[serde(default, deserialize_with = "present")]
    refresh_token: Option<String>,
    #[serde(default, deserialize_with = "present")]
    id_token: Option<String>,
    #[serde(default, deserialize_with = "present")]
    scope: Option<String>,
    #[serde(default, deserialize_with = "present")]
    expires_in: Option<u64>,
}

impl Credentials {
    async fn verified_account(
        &self,
        provider: &Provider,
        expired: bool,
    ) -> Result<String, AccessError> {
        let keys = provider
            .keys(&self.access_token)
            .await
            .map_err(|_| AccessError::Unavailable)?;
        let access = verified_access(
            &self.access_token,
            &keys,
            &self.client_id,
            &self.subject,
            expired,
        )
        .ok_or(AccessError::Unavailable)?;
        if self.expires_at != access.expires_at || !offline(&access.scopes) {
            return Err(AccessError::Unavailable);
        }
        access.account.ok_or(AccessError::Unavailable)
    }

    pub(crate) async fn access(&self, provider: &Provider) -> Result<Access, AccessError> {
        let token = self.access_token.clone().into();
        if self.is_codex() {
            let account_id = self.verified_account(provider, false).await?;
            Ok(Access::Codex { token, account_id })
        } else {
            Ok(Access::Plan(token))
        }
    }

    pub(super) async fn refresh_codex(&self, provider: &Provider) -> Result<Grant, AccessError> {
        let account = self.verified_account(provider, true).await?;
        let request =
            provider
                .http
                .post(format!("{ISSUER}/oauth/token"))
                .json(&serde_json::json!({
                    "client_id": self.client_id,
                    "grant_type": "refresh_token",
                    "refresh_token": self.refresh_token,
                }));
        let (status, bytes) = request_bytes(request).await?;
        if status != StatusCode::OK {
            return Err(failed_exchange(status, &bytes));
        }
        self.rotated(provider, &account, &bytes).await
    }

    pub(super) async fn rotated(
        &self,
        provider: &Provider,
        account: &str,
        bytes: &[u8],
    ) -> Result<Grant, AccessError> {
        let JsonObject(tokens): JsonObject<Rotated> =
            serde_json::from_slice(bytes).map_err(|_| AccessError::Unavailable)?;
        if !jwt(&tokens.access_token)
            || tokens
                .token_type
                .is_some_and(|kind| !kind.eq_ignore_ascii_case("bearer"))
            || tokens
                .expires_in
                .is_some_and(|seconds| !(1..=86_400).contains(&seconds))
            || tokens.scope.as_ref().is_some_and(|s| s.len() > 8192)
        {
            return Err(AccessError::Unavailable);
        }
        let id_token = if let Some(token) = tokens.id_token {
            if !jwt(&token) {
                return Err(AccessError::Unavailable);
            }
            let keys = provider
                .keys(&token)
                .await
                .map_err(|_| AccessError::Unavailable)?;
            if identity(&token, &keys, &self.client_id, None, false).as_ref() != Some(&self.subject)
            {
                return Err(AccessError::Unavailable);
            }
            token
        } else {
            self.id_token.clone()
        };
        let keys = provider
            .keys(&tokens.access_token)
            .await
            .map_err(|_| AccessError::Unavailable)?;
        let claims = verified_access(
            &tokens.access_token,
            &keys,
            &self.client_id,
            &self.subject,
            false,
        )
        .ok_or(AccessError::Unavailable)?;
        if claims.account.as_deref() != Some(account) || !offline(&claims.scopes) {
            return Err(AccessError::Unavailable);
        }
        let scopes = match tokens.scope {
            Some(scope) => scope.split(' ').map(str::to_owned).collect(),
            None => claims.scopes,
        };
        let result = Self {
            client_id: self.client_id.clone(),
            subject: self.subject.clone(),
            access_token: tokens.access_token,
            refresh_token: tokens
                .refresh_token
                .unwrap_or_else(|| self.refresh_token.clone()),
            id_token,
            scopes,
            expires_at: claims.expires_at,
        };
        if !result.valid() {
            return Err(AccessError::Unavailable);
        }
        Ok(Grant::Enabled(result))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn refresh_metadata_accepts_iso_timestamps_and_rejects_bad_dates() {
        for value in [
            "2026-12-15T12:34:56.123456Z",
            "2026-12-15T12:34:56+01:00",
            "2026-12-15T12:34:56",
            "2026-12-15",
        ] {
            assert!(refresh_time(value), "{value}");
        }
        for value in ["", "not-a-date", "2026-19-45", "2026-12-15T25:00:00Z"] {
            assert!(!refresh_time(value));
        }
    }
}
