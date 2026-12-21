//! Public client registration, OIDC verification and direct-plan grants.
//! Neither a redirect nor a token can supply an endpoint or verification key.
mod submitted;

use std::{
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use axum::http::{StatusCode, header};
use jsonwebtoken::{
    Algorithm, DecodingKey, Validation, decode, decode_header, get_current_timestamp,
    jwk::{AlgorithmParameters, JwkSet, KeyAlgorithm, KeyOperations, PublicKeyUse},
};
use oauth2::{
    AuthUrl, ClientId, CsrfToken, PkceCodeChallenge, PkceCodeVerifier, RedirectUrl, Scope,
    basic::BasicClient,
};
use reqwest::{Client, RequestBuilder, Url};
use serde::{Deserialize, Serialize};

use super::{Access, AccessError, Profile, present};
use crate::{
    error::Error,
    model::{JsonObject, MAX_SAFE_INTEGER},
};

pub(super) const ISSUER: &str = "https://auth.openai.com";
const RESOURCE: &str = "https://api.openai.com/v1";
const PLAN: [&str; 3] = [
    "offline_access",
    "resource.invoke",
    "chatgpt.tokens.use.direct",
];
const MAX_TOKEN: usize = 32_768;

pub(super) struct Provider {
    http: Client,
    keys: Mutex<Option<(Instant, Arc<JwkSet>)>>,
}

impl Provider {
    pub fn new() -> Result<Self, &'static str> {
        let http = Client::builder()
            .https_only(true)
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            // Codes and rotating refresh tokens are single-use, even on a lost reply.
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(3))
            .timeout(Duration::from_secs(10))
            .build()
            .map_err(|_| "cannot initialize ChatGPT sign-in")?;
        Ok(Self {
            http,
            keys: Mutex::new(None),
        })
    }

    // Cache only public keys. A new key id bypasses the cache during rotation.
    async fn keys(&self, token: &str) -> Result<Arc<JwkSet>, Error> {
        let kid = decode_header(token)
            .ok()
            .filter(|header| header.alg == Algorithm::RS256)
            .and_then(|header| header.kid)
            .filter(|kid| !kid.trim().is_empty())
            .ok_or(Error::InvalidInput)?;
        if let Some((at, keys)) = self.keys.lock().map_err(|_| Error::Internal)?.as_ref()
            && at.elapsed() < Duration::from_secs(300)
            && keys.find(&kid).is_some()
        {
            return Ok(keys.clone());
        }
        let (status, bytes) =
            request_bytes(self.http.get(format!("{ISSUER}/.well-known/jwks.json")))
                .await
                .map_err(|_| Error::Unavailable)?;
        if status != StatusCode::OK {
            return Err(Error::Unavailable);
        }
        let JsonObject(keys): JsonObject<JwkSet> =
            serde_json::from_slice(&bytes).map_err(|_| Error::Unavailable)?;
        let keys = Arc::new(keys);
        *self.keys.lock().map_err(|_| Error::Internal)? = Some((Instant::now(), keys.clone()));
        Ok(keys)
    }
}

pub(super) struct Authorization {
    pub url: Url,
    pub state: CsrfToken,
    pub host_id: String,
    pub client_id: Option<String>,
    nonce: CsrfToken,
    verifier: PkceCodeVerifier,
    redirect: String,
}

impl Authorization {
    pub fn new(profile: &Profile, port: u16) -> Result<Self, Error> {
        let redirect = format!("http://127.0.0.1:{port}/auth/callback");
        let client_id = profile.client_id.as_deref().filter(|id| valid_client(id));
        let registration = client_id.unwrap_or("dynamic_agent_client");
        let client = BasicClient::new(ClientId::new(registration.to_owned()))
            .set_auth_uri(
                AuthUrl::new(format!("{ISSUER}/api/accounts/authorize"))
                    .map_err(|_| Error::Internal)?,
            )
            .set_redirect_uri(RedirectUrl::new(redirect.clone()).map_err(|_| Error::Internal)?);
        let (challenge, verifier) = PkceCodeChallenge::new_random_sha256_len(64);
        let nonce = CsrfToken::new_random_len(32);
        let scopes = ["openid", "profile", "email"].into_iter().chain(PLAN);
        let mut request = client
            .authorize_url(|| CsrfToken::new_random_len(32))
            .set_pkce_challenge(challenge)
            .add_scopes(scopes.map(|value| Scope::new(value.into())))
            .add_extra_param("resource", RESOURCE)
            .add_extra_param("ext_agent_host_id", profile.host_id.as_str())
            .add_extra_param("nonce", nonce.secret().as_str());
        if client_id.is_none() {
            request = request.add_extra_param("agent_name_hint", "Ainigma Range");
        } else if profile.consent_required.is_some() {
            request = request.add_extra_param("prompt", "consent");
        }
        let (url, state) = request.url();
        Ok(Self {
            url,
            state,
            host_id: profile.host_id.clone(),
            client_id: client_id.map(str::to_owned),
            nonce,
            verifier,
            redirect,
        })
    }

    pub async fn exchange(
        &self,
        provider: &Provider,
        id: &str,
        code: &str,
    ) -> Result<Grant, AccessError> {
        if !valid_client(id)
            || self.client_id.as_deref().is_some_and(|known| known != id)
            || !opaque(code, 4096)
        {
            return Err(AccessError::Unavailable);
        }
        let request = provider
            .http
            .post(format!("{ISSUER}/api/accounts/oauth/token"))
            .form(&[
                ("grant_type", "authorization_code"),
                ("client_id", id),
                ("resource", RESOURCE),
                ("redirect_uri", self.redirect.as_str()),
                ("code", code),
                ("code_verifier", self.verifier.secret().as_str()),
            ]);
        issue(provider, request, id, Some(self.nonce.secret()), None).await
    }
}

pub(super) fn opaque(value: &str, max: usize) -> bool {
    (1..=max).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_graphic())
}

fn base64_url(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

pub(super) fn valid_client(id: &str) -> bool {
    id.len() <= 256 && id.strip_prefix("oaiapp_").is_some_and(base64_url)
}

pub(super) fn codex_client(id: &str) -> bool {
    id.len() <= 256 && id.strip_prefix("app_").is_some_and(base64_url)
}

pub(super) fn valid_registration(id: &str) -> bool {
    valid_client(id) || codex_client(id)
}

fn bearer(token: &str) -> bool {
    let value = token.trim_end_matches('=');
    !value.is_empty()
        && token.len() <= MAX_TOKEN
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._~+/-".contains(&b))
}

fn jwt(token: &str) -> bool {
    token.len() <= MAX_TOKEN && token.split('.').count() == 3 && token.split('.').all(base64_url)
}

fn valid_scopes(scopes: &[String]) -> bool {
    scopes.len() <= 64
        && scopes
            .iter()
            .all(|s| opaque(s, 128) && !s.contains(['"', '\\']))
}

fn allows_plan(scopes: &[String]) -> bool {
    PLAN.iter()
        .all(|required| scopes.iter().any(|scope| scope == required))
}

fn offline(scopes: &[String]) -> bool {
    scopes.iter().any(|scope| scope == "offline_access")
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub(super) struct Credentials {
    pub client_id: String,
    pub subject: String,
    pub access_token: String,
    refresh_token: String,
    id_token: String,
    pub expires_at: u64,
    scopes: Vec<String>,
}

impl Credentials {
    pub fn is_codex(&self) -> bool {
        codex_client(&self.client_id)
    }

    pub fn valid(&self) -> bool {
        valid_registration(&self.client_id)
            && opaque(&self.subject, 255)
            && bearer(&self.access_token)
            && opaque(&self.refresh_token, MAX_TOKEN)
            && jwt(&self.id_token)
            && (1..=MAX_SAFE_INTEGER).contains(&self.expires_at)
            && valid_scopes(&self.scopes)
            && if self.is_codex() {
                jwt(&self.access_token) && offline(&self.scopes)
            } else {
                allows_plan(&self.scopes)
            }
    }

    pub async fn refresh(&self, provider: &Provider) -> Result<Grant, AccessError> {
        if self.is_codex() {
            return self.refresh_codex(provider).await;
        }
        let request = provider
            .http
            .post(format!("{ISSUER}/api/accounts/oauth/token"))
            .form(&[
                ("grant_type", "refresh_token"),
                ("client_id", self.client_id.as_str()),
                ("resource", RESOURCE),
                ("refresh_token", self.refresh_token.as_str()),
            ]);
        issue(provider, request, &self.client_id, None, Some(self)).await
    }

    pub async fn revoke(&self, provider: &Provider) -> bool {
        // Revocation is idempotent. Retry one transport or server failure.
        for attempt in 0..2 {
            let body = serde_json::json!({
                "client_id": self.client_id,
                "token_type_hint": "refresh_token",
                "token": self.refresh_token,
            });
            let request = if self.is_codex() {
                provider
                    .http
                    .post(format!("{ISSUER}/oauth/revoke"))
                    .json(&body)
            } else {
                provider
                    .http
                    .post(format!("{ISSUER}/api/accounts/oauth/revoke"))
                    .form(&body)
            }
            .timeout(Duration::from_secs(5));
            if let Ok((status, bytes)) = request_bytes(request).await
                && !status.is_server_error()
            {
                return if self.is_codex() {
                    status.is_success()
                } else {
                    status == StatusCode::OK && bytes.is_empty()
                };
            }
            if attempt == 0 {
                tokio::time::sleep(Duration::from_millis(500)).await;
            }
        }
        false
    }
}

async fn request_bytes(request: RequestBuilder) -> Result<(StatusCode, Vec<u8>), AccessError> {
    let mut response = request
        .header(header::ACCEPT, "application/json")
        .header(header::CACHE_CONTROL, "no-store")
        .send()
        .await
        .map_err(|_| AccessError::Unavailable)?;
    let mut bytes = Vec::new();
    while let Some(chunk) = response
        .chunk()
        .await
        .map_err(|_| AccessError::Unavailable)?
    {
        if bytes.len() + chunk.len() > 128 * 1024 {
            return Err(AccessError::Unavailable);
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok((response.status(), bytes))
}

#[derive(Deserialize)]
struct Claims {
    iss: String,
    sub: String,
    aud: serde_json::Value,
    iat: u64,
    exp: u64,
    #[serde(default, deserialize_with = "present")]
    nbf: Option<u64>,
    #[serde(default, deserialize_with = "present")]
    azp: Option<String>,
    #[serde(default, deserialize_with = "present")]
    nonce: Option<String>,
    #[serde(default, deserialize_with = "present")]
    client_id: Option<String>,
    #[serde(default, deserialize_with = "present")]
    scope: Option<String>,
    #[serde(default, deserialize_with = "present")]
    scp: Option<Vec<String>>,
    #[serde(rename = "https://api.openai.com/auth")]
    auth: Option<JsonObject<Account>>,
}

#[derive(Deserialize)]
struct Account {
    chatgpt_account_id: Option<String>,
}

fn signed(token: &str, keys: &JwkSet, audience: &str, allow_expired: bool) -> Option<Claims> {
    let header = decode_header(token).ok()?;
    let kid = header.kid.filter(|kid| !kid.trim().is_empty())?;
    if header.alg != Algorithm::RS256 || header.crit.is_some() {
        return None;
    }
    let mut matching = keys
        .keys
        .iter()
        .filter(|key| key.common.key_id.as_ref() == Some(&kid));
    let key = matching.next()?;
    if matching.next().is_some()
        || !matches!(key.algorithm, AlgorithmParameters::RSA(_))
        || !matches!(key.common.key_algorithm, None | Some(KeyAlgorithm::RS256))
        || !matches!(
            key.common.public_key_use,
            None | Some(PublicKeyUse::Signature)
        )
        || key
            .common
            .key_operations
            .as_ref()
            .is_some_and(|ops| !ops.contains(&KeyOperations::Verify))
    {
        return None;
    }
    let mut validation = Validation::new(Algorithm::RS256);
    validation.set_required_spec_claims(&["sub", "exp", "iss", "aud"]);
    validation.set_issuer(&[ISSUER]);
    validation.set_audience(&[audience]);
    // A manually submitted login can already need rotation. Verify the signed
    // lifetime even then, and never return an expired token for inference.
    validation.validate_exp = !allow_expired;
    validation.leeway = 0;
    validation.validate_nbf = true;
    let key = DecodingKey::from_jwk(key).ok()?;
    let claims = decode::<Claims>(token, &key, &validation).ok()?.claims;
    let now = get_current_timestamp();
    if claims.iss != ISSUER
        || !opaque(&claims.sub, 255)
        || claims.iat == 0
        || claims.iat > now + 5
        || claims.exp <= claims.iat
        || claims.nbf.is_some_and(|start| start >= claims.exp)
        || (!allow_expired && claims.exp <= now)
        || claims.exp > MAX_SAFE_INTEGER
    {
        return None;
    }
    Some(claims)
}

fn identity(
    token: &str,
    keys: &JwkSet,
    client: &str,
    nonce: Option<&str>,
    allow_expired: bool,
) -> Option<String> {
    let claims = signed(token, keys, client, allow_expired)?;
    let multiple = claims.aud.as_array().is_some_and(|values| values.len() > 1);
    if ((multiple || claims.azp.is_some()) && claims.azp.as_deref() != Some(client))
        || (nonce.is_some() && claims.nonce.as_deref() != nonce)
    {
        return None;
    }
    Some(claims.sub)
}

#[derive(Deserialize)]
struct Tokens {
    token_type: String,
    access_token: String,
    expires_in: u64,
    #[serde(default, deserialize_with = "present")]
    refresh_token: Option<String>,
    #[serde(default, deserialize_with = "present")]
    id_token: Option<String>,
    #[serde(default, deserialize_with = "present")]
    scope: Option<String>,
}

pub(super) enum Grant {
    Enabled(Credentials),
    ConsentRequired(String),
}

fn failed_exchange(status: StatusCode, bytes: &[u8]) -> AccessError {
    // Only a confirmed terminal error permits deleting a stored grant.
    #[derive(Deserialize)]
    struct Failure {
        error: Reason,
    }
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Reason {
        Flat(String),
        Nested(JsonObject<Nested>),
    }
    #[derive(Deserialize)]
    struct Nested {
        code: String,
    }
    if status == StatusCode::TOO_MANY_REQUESTS {
        return AccessError::Limited;
    }
    if matches!(status, StatusCode::BAD_REQUEST | StatusCode::UNAUTHORIZED)
        && let Ok(JsonObject(failure)) = serde_json::from_slice::<JsonObject<Failure>>(bytes)
    {
        let (Reason::Flat(reason) | Reason::Nested(JsonObject(Nested { code: reason }))) =
            failure.error;
        if matches!(
            reason.as_str(),
            "invalid_grant"
                | "invalid_refresh_token"
                | "token_expired"
                | "refresh_token_expired"
                | "refresh_token_invalidated"
                | "refresh_token_reused"
        ) {
            return AccessError::SignInRequired;
        }
    }
    AccessError::Unavailable
}

pub(super) fn now_ms() -> u64 {
    (time::OffsetDateTime::now_utc().unix_timestamp_nanos() / 1_000_000) as u64
}

async fn issue(
    provider: &Provider,
    request: RequestBuilder,
    client: &str,
    nonce: Option<&str>,
    previous: Option<&Credentials>,
) -> Result<Grant, AccessError> {
    let started = now_ms();
    let (status, bytes) = request_bytes(request).await?;
    if status != StatusCode::OK {
        return Err(failed_exchange(status, &bytes));
    }
    let JsonObject(tokens): JsonObject<Tokens> =
        serde_json::from_slice(&bytes).map_err(|_| AccessError::Unavailable)?;
    if !tokens.token_type.eq_ignore_ascii_case("bearer")
        || !bearer(&tokens.access_token)
        || !(1..=86_400).contains(&tokens.expires_in)
        || tokens
            .scope
            .as_ref()
            .is_some_and(|scope| scope.len() > 8192)
        || tokens
            .refresh_token
            .as_deref()
            .is_some_and(|token| !opaque(token, MAX_TOKEN))
    {
        return Err(AccessError::Unavailable);
    }
    let keys = match tokens.id_token.as_deref() {
        Some(token) if jwt(token) => Some(
            provider
                .keys(token)
                .await
                .map_err(|_| AccessError::Unavailable)?,
        ),
        None => None,
        _ => return Err(AccessError::Unavailable),
    };
    grant(tokens, keys.as_deref(), started, client, nonce, previous)
}

fn grant(
    tokens: Tokens,
    keys: Option<&JwkSet>,
    started: u64,
    client: &str,
    nonce: Option<&str>,
    previous: Option<&Credentials>,
) -> Result<Grant, AccessError> {
    let (subject, id_token) = match (tokens.id_token, keys, previous) {
        (Some(token), Some(keys), _) => {
            let sub =
                identity(&token, keys, client, nonce, false).ok_or(AccessError::Unavailable)?;
            if previous.is_some_and(|saved| saved.subject != sub) {
                return Err(AccessError::Unavailable);
            }
            (sub, token)
        }
        (None, None, Some(saved)) => (saved.subject.clone(), saved.id_token.clone()),
        _ => return Err(AccessError::Unavailable),
    };
    let scopes = match tokens.scope {
        Some(scope) => scope.split(' ').map(str::to_owned).collect(),
        None => previous
            .map(|saved| saved.scopes.clone())
            .unwrap_or_default(),
    };
    if !valid_scopes(&scopes) {
        return Err(AccessError::Unavailable);
    }
    if !allows_plan(&scopes) {
        return Ok(Grant::ConsentRequired(subject));
    }
    let expires_at = started + tokens.expires_in * 1000;
    if expires_at <= now_ms() {
        return Err(AccessError::Unavailable);
    }
    Ok(Grant::Enabled(Credentials {
        client_id: client.to_owned(),
        subject,
        access_token: tokens.access_token,
        refresh_token: tokens.refresh_token.ok_or(AccessError::Unavailable)?,
        id_token,
        expires_at,
        scopes,
    }))
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use aws_lc_rs::{
        rand::SystemRandom,
        rsa::{KeyPair, KeySize},
        signature::{KeyPair as _, RSA_PKCS1_SHA256},
    };
    use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD as BASE64};
    use serde_json::{Value, json};
    use sha2::{Digest, Sha256};

    use super::*;

    const CLIENT: &str = "oaiapp_fixture";

    #[test]
    fn public_registration_uses_s256_and_renews_only_its_own_client() {
        let mut profile = Profile::new();
        let start = Authorization::new(&profile, 12345).ok().unwrap();
        let params: BTreeMap<_, _> = start.url.query_pairs().collect();
        assert_eq!(start.url.origin().ascii_serialization(), ISSUER);
        assert_eq!(start.url.path(), "/api/accounts/authorize");
        assert_eq!(
            params["redirect_uri"],
            "http://127.0.0.1:12345/auth/callback"
        );
        assert_eq!(params["client_id"], "dynamic_agent_client");
        assert_eq!(params["agent_name_hint"], "Ainigma Range");
        assert_eq!(params["ext_agent_host_id"], profile.host_id);
        assert_eq!(params["resource"], RESOURCE);
        assert_eq!(
            params["scope"],
            "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
        );
        assert_eq!(params["code_challenge_method"], "S256");
        assert_eq!(
            params["code_challenge"],
            BASE64.encode(Sha256::digest(start.verifier.secret()))
        );
        assert!(!params.contains_key("prompt"));
        profile.client_id = Some(CLIENT.into());
        profile.subject = Some("user".into());
        profile.consent_required = Some(true);
        let next = Authorization::new(&profile, 12345).ok().unwrap();
        let again: BTreeMap<_, _> = next.url.query_pairs().collect();
        assert_eq!(again["client_id"], CLIENT);
        assert_eq!(again["prompt"], "consent");
        assert!(!again.contains_key("agent_name_hint"));
        for field in ["state", "nonce", "code_challenge"] {
            assert_ne!(again[field], params[field]);
            assert!(params[field].len() >= 43);
        }
    }

    fn sign(key: &KeyPair, claims: &Value) -> String {
        let header = BASE64.encode(br#"{"alg":"RS256","kid":"fixture"}"#);
        let input = format!("{header}.{}", BASE64.encode(claims.to_string()));
        let mut signature = vec![0; key.public_modulus_len()];
        key.sign(
            &RSA_PKCS1_SHA256,
            &SystemRandom::new(),
            input.as_bytes(),
            &mut signature,
        )
        .unwrap();
        format!("{input}.{}", BASE64.encode(signature))
    }

    fn keys(pair: &KeyPair) -> JwkSet {
        let public = pair.public_key();
        serde_json::from_value(json!({"keys":[{
            "kty":"RSA","kid":"fixture","alg":"RS256","use":"sig",
            "n":BASE64.encode(public.modulus().big_endian_without_leading_zero()),
            "e":BASE64.encode(public.exponent().big_endian_without_leading_zero()),
        }]}))
        .unwrap()
    }

    fn submission(
        key: &KeyPair,
        client: &str,
        id: &Value,
        access: &Value,
    ) -> crate::connection::CodexAuth {
        serde_json::from_value(json!({
            "auth_mode":"chatgpt", "OPENAI_API_KEY":"discard-this-field",
            "last_refresh":"2026-01-02T03:04:05.000Z",
            "tokens":{
                "id_token":sign(key,id),"access_token":sign(key,access),
                "refresh_token":"synthetic-refresh","account_id":"account",
                "oauth_provenance":{"issuer":ISSUER,"client_id":client}
            }
        }))
        .unwrap()
    }

    // Only the isolated Vault suite supplies a disposable operator session.
    // Seed this test instance's public key cache, never a production issuer override.
    #[tokio::test]
    #[ignore = "vp run range:test:vault supplies a disposable project and operator"]
    async fn signed_submission_round_trips_in_vault() {
        use crate::{
            connection,
            subscription::{PROVIDER, Subscription},
        };
        let database = std::env::var("RANGE_DATABASE_URL").unwrap();
        assert!(
            database.starts_with("postgresql://ainigma_range_api_dev:")
                && database.ends_with("@127.0.0.1:58322/postgres")
        );
        let db = ainigma_range_api::database().await.unwrap();
        let mut operator = String::new();
        std::io::stdin().read_line(&mut operator).unwrap();
        let operator = operator.trim();
        let owner = crate::routes::live_operator(&db, operator)
            .await
            .ok()
            .unwrap()
            .user_id;
        let sub = Subscription::new(db, owner, connection::LOCAL_ORIGIN.to_owned(), None).unwrap();
        let core = &sub.core;
        let old = core.read().await.ok().unwrap();
        assert!(old.profile.credentials.is_none());
        let key = KeyPair::generate(KeySize::Rsa2048).unwrap();
        *core.provider.keys.lock().unwrap() = Some((Instant::now(), Arc::new(keys(&key))));
        let now = get_current_timestamp();
        let id = json!({"iss":ISSUER,"aud":CLIENT,"sub":"fixture","iat":now-5,"exp":now+600});
        let access = json!({"iss":ISSUER,"aud":RESOURCE,"client_id":CLIENT,"sub":"fixture",
            "iat":now-5,"exp":now+600,"scope":PLAN.join(" ")});
        let auth = submission(&key, CLIENT, &id, &access);
        let mut invalid = auth.clone();
        invalid.tokens.id_token.push('a');
        assert!(matches!(
            sub.import(operator, Box::new(invalid)).await,
            Err(Error::InvalidInput)
        ));
        assert!(core.read().await.ok().unwrap().raw == old.raw);
        assert!(sub.import(operator, Box::new(auth)).await.is_ok());
        let saved = core.read().await.ok().unwrap();
        assert!(saved.profile.host_id == old.profile.host_id);
        assert!(saved.profile.credentials.is_some());
        assert!(!saved.raw.as_deref().unwrap().contains("discard-this-field"));
        assert!(matches!(sub.access().await, Ok(Access::Plan(_))));
        let prior = old.raw.as_deref().unwrap();
        assert!(
            !core
                .vault
                .write(owner, PROVIDER, prior, Some(prior))
                .await
                .ok()
                .unwrap()
        );
        assert!(
            core.vault
                .write(owner, PROVIDER, prior, saved.raw.as_deref())
                .await
                .ok()
                .unwrap()
        );
    }

    #[tokio::test]
    async fn manual_submission_verifies_both_signed_subjects_account_and_permissions() {
        let key = KeyPair::generate(KeySize::Rsa2048).unwrap();
        let provider = Provider::new().unwrap();
        *provider.keys.lock().unwrap() = Some((Instant::now(), Arc::new(keys(&key))));
        let now = get_current_timestamp();
        let client = "app_fixture";
        let id = json!({
            "iss":ISSUER,"aud":client,"sub":"user","iat":now-60,"exp":now+300,
        });
        let access = json!({
            "iss":ISSUER,"aud":RESOURCE,"client_id":client,"sub":"user",
            "iat":now-60,"exp":now+300,"scp":["openid","offline_access"],
            "https://api.openai.com/auth":{"chatgpt_account_id":"account"}
        });
        let submission =
            |client: &str, id: &Value, access: &Value| submission(&key, client, id, access);
        let saved = provider
            .import(submission(client, &id, &access))
            .await
            .ok()
            .unwrap();
        assert_eq!(saved.subject, "user");
        assert!(
            !serde_json::to_string(&saved)
                .unwrap()
                .contains("discard-this-field")
        );
        let grant = saved.access(&provider).await.unwrap();
        assert_eq!(grant.account_id(), Some("account"));
        let replacement = json!({
            "access_token":sign(&key,&access),
            "refresh_token":"rotated",
        })
        .to_string();
        let Grant::Enabled(next) = saved
            .rotated(&provider, "account", replacement.as_bytes())
            .await
            .unwrap()
        else {
            panic!("expected rotation");
        };
        assert_eq!(next.refresh_token, "rotated");
        assert_eq!(next.subject, "user");
        assert!(
            saved
                .rotated(&provider, "different", replacement.as_bytes())
                .await
                .is_err()
        );
        for (field, invalid) in [
            ("iss", json!("https://example.test")),
            ("aud", json!("other")),
            ("client_id", json!("app_another")),
            ("sub", json!("someone-else")),
            ("scp", json!(["openid"])),
            ("https://api.openai.com/auth", json!({})),
            (
                "https://api.openai.com/auth",
                json!({"chatgpt_account_id":"different"}),
            ),
        ] {
            let mut changed = access.clone();
            changed[field] = invalid;
            assert!(
                matches!(
                    provider.import(submission(client, &id, &changed)).await,
                    Err(Error::InvalidInput)
                ),
                "{field}"
            );
        }
        let mut expired = access.clone();
        expired["exp"] = json!(now - 1);
        let mut expired_id = id.clone();
        expired_id["exp"] = json!(now - 1);
        let saved = provider
            .import(submission(client, &expired_id, &expired))
            .await
            .ok()
            .unwrap();
        assert!(saved.access(&provider).await.is_err());
        let mut direct_id = id.clone();
        direct_id["aud"] = json!(CLIENT);
        let mut direct = access.clone();
        direct["client_id"] = json!(CLIENT);
        assert!(matches!(
            provider
                .import(submission(CLIENT, &direct_id, &direct))
                .await,
            Err(Error::InvalidInput)
        ));
        direct.as_object_mut().unwrap().remove("scp");
        direct["scope"] = json!(PLAN.join(" "));
        let saved = provider
            .import(submission(CLIENT, &direct_id, &direct))
            .await
            .ok()
            .unwrap();
        assert!(matches!(saved.access(&provider).await, Ok(Access::Plan(_))));
    }

    #[test]
    fn signed_identity_is_bound_to_issuer_client_nonce_and_current_lifetime() {
        let key = KeyPair::generate(KeySize::Rsa2048).unwrap();
        let mut trusted = keys(&key);
        let now = get_current_timestamp();
        let claims = json!({
            "iss":ISSUER,"aud":CLIENT,"sub":"user","iat":now,"exp":now+600,"nonce":"challenge"
        });
        let token = sign(&key, &claims);
        let verify =
            |token: &str, keys: &JwkSet| identity(token, keys, CLIENT, Some("challenge"), false);
        assert_eq!(verify(&token, &trusted).as_deref(), Some("user"));
        assert!(verify(&token, &keys(&KeyPair::generate(KeySize::Rsa2048).unwrap())).is_none());
        for (field, invalid) in [
            ("iss", json!("https://example.test")),
            ("aud", json!("oaiapp_other")),
            ("aud", json!([CLIENT, "other"])),
            ("azp", json!("oaiapp_other")),
            ("sub", json!(" ")),
            ("exp", json!(now - 1)),
            ("iat", json!(now + 60)),
            ("nbf", json!(now + 60)),
            ("nbf", json!("bad")),
            ("nonce", json!("other")),
            ("nonce", Value::Null),
        ] {
            let mut changed = claims.clone();
            changed[field] = invalid;
            assert!(verify(&sign(&key, &changed), &trusted).is_none(), "{field}");
        }
        trusted.keys.push(trusted.keys[0].clone());
        assert!(verify(&token, &trusted).is_none());
    }

    #[test]
    fn refresh_requires_a_replacement_and_preserves_or_withdraws_plan_scopes() {
        let saved = Credentials {
            client_id: CLIENT.into(),
            subject: "user".into(),
            access_token: "old".into(),
            refresh_token: "one".into(),
            id_token: "a.b.c".into(),
            scopes: PLAN.map(String::from).into(),
            expires_at: 1,
        };
        let refresh = |scope: Option<&str>, replacement: Option<&str>| {
            let tokens = Tokens {
                token_type: "bearer".into(),
                access_token: "new".into(),
                expires_in: 3600,
                refresh_token: replacement.map(str::to_owned),
                id_token: None,
                scope: scope.map(str::to_owned),
            };
            grant(tokens, None, now_ms(), CLIENT, None, Some(&saved))
        };
        let Grant::Enabled(next) = refresh(None, Some("two")).unwrap() else {
            panic!()
        };
        assert_eq!(next.scopes, saved.scopes);
        assert_eq!(next.id_token, saved.id_token);
        assert_eq!(next.refresh_token, "two");
        assert!(matches!(refresh(None, None), Err(AccessError::Unavailable)));
        assert!(matches!(
            refresh(Some("openid"), None),
            Ok(Grant::ConsentRequired(_))
        ));
        assert!(matches!(
            refresh(Some("broken\nscope"), Some("two")),
            Err(AccessError::Unavailable)
        ));
    }

    #[test]
    fn only_a_confirmed_terminal_response_can_clear_credentials() {
        let reason = br#"{"error":{"code":"refresh_token_reused"}}"#;
        assert_eq!(
            failed_exchange(StatusCode::UNAUTHORIZED, reason),
            AccessError::SignInRequired
        );
        assert_eq!(
            failed_exchange(StatusCode::BAD_REQUEST, br#"{"error":"invalid_grant"}"#),
            AccessError::SignInRequired
        );
        assert_eq!(
            failed_exchange(StatusCode::TOO_MANY_REQUESTS, reason),
            AccessError::Limited
        );
        assert_eq!(
            failed_exchange(StatusCode::BAD_GATEWAY, reason),
            AccessError::Unavailable
        );
        for body in [
            r#"{"error":"unavailable"}"#,
            r#"{"error":["invalid_grant"]}"#,
            r#"{"error":"unknown","error":"invalid_grant"}"#,
            "sensitive diagnostic",
        ] {
            assert_eq!(
                failed_exchange(StatusCode::BAD_REQUEST, body.as_bytes()),
                AccessError::Unavailable
            );
        }
    }
}
