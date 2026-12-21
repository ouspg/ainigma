use std::time::Duration;

use ainigma_range_api::{COOKIE, REFRESH_COOKIE, hex_digest};
use axum::{
    Extension,
    extract::{FromRequestParts, Request},
    http::{HeaderMap, HeaderValue, Method, StatusCode, header, request::Parts},
    middleware::Next,
    response::{IntoResponse, Response},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use reqwest::{Client, RequestBuilder};
use serde::{Deserialize, de::DeserializeOwned};
use serde_json::json;
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use time::OffsetDateTime;
use uuid::Uuid;

use crate::{App, error::Error, model::Login};

pub const CSRF: &str = "x-csrf-token";

// Supabase keeps session_id stable across access and refresh token rotation.
pub fn csrf(token: &str) -> String {
    let hash = Sha256::new()
        .chain_update(b"range-csrf-v1:")
        .chain_update(token)
        .finalize();
    // Let the HTTPS proxy identify our proof without reserving an
    // application's own X-CSRF-Token header or digest format.
    format!("rc_{}", base16ct::lower::encode_string(&hash))
}

// A retry can recover the same short-lived credential on any replica.
// Only its verifier is stored. The public request UUID alone grants no access.
pub(crate) fn runner_key(token: &str, request_id: Uuid) -> Result<String, Error> {
    use hmac::{Hmac, KeyInit, Mac};
    let mut mac = Hmac::<Sha256>::new_from_slice(token.as_bytes()).map_err(|_| Error::Internal)?;
    mac.update(b"ainigma-range-runner-lease-v1:");
    mac.update(request_id.as_bytes());
    Ok(format!(
        "ra_{}",
        base16ct::lower::encode_string(&mac.finalize().into_bytes())
    ))
}

const MAX_COOKIE: usize = 3800;

fn token_value(value: &str) -> bool {
    (1..=MAX_COOKIE).contains(&value.len())
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'))
}

pub fn set_cookies(response: &mut Response, tokens: Option<&Tokens>) -> Result<(), Error> {
    for (name, value) in [
        (COOKIE, tokens.map(|pair| pair.access_token.as_str())),
        (
            REFRESH_COOKIE,
            tokens.map(|pair| pair.refresh_token.as_str()),
        ),
    ] {
        if value.is_some_and(|v| !token_value(v)) {
            return Err(Error::Unavailable);
        }
        let mut cookie = HeaderValue::from_str(&format!(
            "{name}={}; Path=/; Secure; HttpOnly; SameSite=Strict{}",
            value.unwrap_or_default(),
            if value.is_none() { "; Max-Age=0" } else { "" },
        ))
        .map_err(|_| Error::Internal)?;
        cookie.set_sensitive(true);
        response.headers_mut().append(header::SET_COOKIE, cookie);
    }
    Ok(())
}

pub(crate) fn single<'a>(headers: &'a HeaderMap, name: &str) -> Result<Option<&'a str>, Error> {
    ainigma_range_api::single(headers, name).map_err(|_| Error::InvalidInput)
}

fn cookie<'a>(headers: &'a HeaderMap, name: &str) -> Result<Option<&'a str>, Error> {
    let mut found = None;
    for pair in single(headers, "cookie")?.unwrap_or_default().split(';') {
        if let Some((key, value)) = pair.trim().split_once('=')
            && key == name
            && (found.replace(value).is_some() || !token_value(value))
        {
            return Err(Error::Unauthorized);
        }
    }
    Ok(found)
}

pub struct LoginOrigin(pub Option<Tokens>);

impl FromRequestParts<App> for LoginOrigin {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        let headers = &parts.headers;
        if single(headers, "origin")? != Some(app.origin.as_str())
            || headers.contains_key(header::AUTHORIZATION)
        {
            return Err(Error::Forbidden);
        }
        // A fresh login also recovers a missing cookie or a pre-migration browser.
        let previous = cookie(headers, COOKIE)?
            .zip(cookie(headers, REFRESH_COOKIE)?)
            .map(|(access, refresh)| Tokens {
                access_token: access.to_owned(),
                refresh_token: refresh.to_owned(),
            });
        Ok(Self(previous))
    }
}

// Only Supabase-verified session IDs reach the private SQL functions. Never
// accept one from a header, a request body or a merely decoded access token.
#[derive(Clone)]
pub struct Verified {
    pub session_id: Uuid,
    pub user_id: Uuid,
    pub access_token: String,
}

pub async fn authenticate(
    Extension(app): Extension<App>,
    mut req: Request,
    next: Next,
) -> Result<Response, Error> {
    let headers = req.headers();
    let access = cookie(headers, COOKIE)?;
    let refresh = cookie(headers, REFRESH_COOKIE)?;
    let (access, refresh) = match (access, refresh) {
        (None, None) => return Ok(next.run(req).await),
        (Some(a), Some(r)) if !headers.contains_key(header::AUTHORIZATION) => (a, r),
        _ => return Err(Error::Unauthorized),
    };
    let origin = single(headers, "origin")?;
    let proof = single(headers, CSRF)?;
    // Reject cross-origin and stale-tab requests before asking Auth to rotate
    // anything. These untrusted claims never establish identity.
    let hint = claims(access)?;
    if origin.is_some_and(|s| s != app.origin)
        || (requires_csrf(req.method()) && (origin.is_none() || proof.is_none()))
        || proof.is_some_and(|p| {
            !bool::from(
                csrf(&hint.session_id.to_string())
                    .as_bytes()
                    .ct_eq(p.as_bytes()),
            )
        })
    {
        return Err(Error::Forbidden);
    }

    // Once the origin and proof match, a logout must clear both credentials
    // even if Auth cannot confirm revocation. Never rotate them back in.
    let logout = req.method() == Method::POST && req.uri().path() == "/v1/logout";
    let resolved = app.auth.resolve(access, refresh, hint).await;
    let (mut response, rotated) = match resolved {
        Ok((verified, rotated)) => {
            req.extensions_mut().insert(verified);
            (next.run(req).await, rotated)
        }
        Err(error) if logout => (error.into_response(), None),
        Err(error) => return Err(error),
    };
    if logout {
        set_cookies(&mut response, None)?;
    } else if let Some(tokens) = &rotated
        && response.status() != StatusCode::UNAUTHORIZED
    {
        set_cookies(&mut response, Some(tokens))?;
    }
    Ok(response)
}

// These extractors enforce credential type and browser protections. PostgreSQL
// validates the credential and live permissions in the operation's transaction.
pub struct Operator(pub String);
pub struct Agent(pub String);
pub struct Runner;
pub enum OperatorOrAgent {
    Operator(Operator),
    Agent(Agent),
}

impl FromRequestParts<App> for Operator {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        match OperatorOrAgent::from_request_parts(parts, app).await? {
            OperatorOrAgent::Operator(operator) => Ok(operator),
            OperatorOrAgent::Agent(_) => Err(Error::Forbidden),
        }
    }
}

impl FromRequestParts<App> for Agent {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        match OperatorOrAgent::from_request_parts(parts, app).await? {
            OperatorOrAgent::Agent(agent) => Ok(agent),
            OperatorOrAgent::Operator(_) => Err(Error::Forbidden),
        }
    }
}

impl OperatorOrAgent {
    pub fn secret(&self) -> &str {
        match self {
            Self::Operator(Operator(value)) | Self::Agent(Agent(value)) => value,
        }
    }
}

pub fn requires_csrf(method: &Method) -> bool {
    !matches!(*method, Method::GET | Method::HEAD)
}

impl FromRequestParts<App> for Runner {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        let headers = &parts.headers;
        if cookie(headers, COOKIE)?.is_some() || cookie(headers, REFRESH_COOKIE)?.is_some() {
            return Err(Error::Forbidden);
        }
        let bearer = single(headers, "authorization")?.ok_or(Error::Unauthorized)?;
        let token = bearer.strip_prefix("Bearer ").ok_or(Error::Unauthorized)?;
        let expected = app.runner_token.as_deref().ok_or(Error::Forbidden)?;
        if !hex_digest(token) || !bool::from(token.as_bytes().ct_eq(expected.as_bytes())) {
            return Err(Error::Forbidden);
        }
        Ok(Self)
    }
}

impl FromRequestParts<App> for OperatorOrAgent {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        let headers = &parts.headers;
        let origin = single(headers, "origin")?;
        if origin.is_some_and(|origin| origin != app.origin) {
            return Err(Error::Forbidden);
        }
        if let Some(identity) = parts.extensions.get::<Verified>() {
            return Ok(Self::Operator(Operator(identity.session_id.to_string())));
        }
        let bearer = single(headers, "authorization")?;
        if cookie(headers, COOKIE)?.is_some() || cookie(headers, REFRESH_COOKIE)?.is_some() {
            return Err(if bearer.is_some() {
                Error::Unauthorized
            } else {
                Error::Forbidden
            });
        }
        let key = bearer
            .and_then(|v| v.strip_prefix("Bearer "))
            .ok_or(Error::Unauthorized)?;
        if !key.strip_prefix("ra_").is_some_and(hex_digest) {
            return Err(Error::Unauthorized);
        }
        Ok(Self::Agent(Agent(key.to_owned())))
    }
}

#[derive(Clone)]
pub struct Supabase {
    client: Client,
    url: String,
    key: HeaderValue,
}

#[derive(Deserialize)]
struct User {
    id: Uuid,
    #[serde(default)]
    factors: Vec<Factor>,
}

#[derive(Deserialize)]
struct Factor {
    id: Uuid,
    factor_type: String,
    status: String,
}

impl Factor {
    fn verified_totp(&self) -> bool {
        self.factor_type == "totp" && self.status == "verified"
    }
}

#[derive(Deserialize)]
pub struct Tokens {
    pub access_token: String,
    refresh_token: String,
}

#[derive(Deserialize)]
struct Grant {
    #[serde(flatten)]
    tokens: Tokens,
    user: User,
}

#[derive(Deserialize)]
struct Challenge {
    id: Uuid,
}

#[derive(Deserialize)]
struct Claims {
    aal: String,
    session_id: Uuid,
    sub: Uuid,
    exp: i64,
}

fn claims(token: &str) -> Result<Claims, Error> {
    payload::<Claims>(token)
        .filter(|c| c.aal == "aal2")
        .ok_or(Error::Unauthorized)
}

fn payload<T: DeserializeOwned>(token: &str) -> Option<T> {
    let mut parts = token.split('.');
    parts.next()?;
    let encoded = parts.next()?;
    parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    serde_json::from_slice(&URL_SAFE_NO_PAD.decode(encoded).ok()?).ok()
}

impl Supabase {
    pub fn new(url: String, key: &str) -> Result<Self, &'static str> {
        if !key.starts_with("sb_publishable_")
            && !payload::<serde_json::Value>(key).is_some_and(|claims| claims["role"] == "anon")
        {
            return Err("RANGE_PUBLISHABLE_KEY must be a publishable or legacy anon key");
        }
        let mut key = HeaderValue::from_str(key).map_err(|_| "invalid RANGE_PUBLISHABLE_KEY")?;
        key.set_sensitive(true);
        let client = Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(1))
            .timeout(Duration::from_secs(3))
            .pool_max_idle_per_host(4)
            .build()
            .map_err(|_| "cannot initialize Auth HTTP client")?;
        Ok(Self {
            client,
            url: format!("{url}/auth/v1"),
            key,
        })
    }

    async fn send(&self, request: RequestBuilder) -> Result<reqwest::Response, Error> {
        let response = request
            .header("apikey", self.key.clone())
            .send()
            .await
            .map_err(|_| Error::Unavailable)?;
        match response.status() {
            StatusCode::TOO_MANY_REQUESTS => Err(Error::Throttled),
            status if status.is_client_error() => Err(Error::Unauthorized),
            status if status.is_success() => Ok(response),
            _ => Err(Error::Unavailable),
        }
    }

    async fn request<T: DeserializeOwned>(&self, request: RequestBuilder) -> Result<T, Error> {
        let mut response = self.send(request).await?;
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| Error::Unavailable)? {
            if bytes.len() + chunk.len() > 64 * 1024 {
                return Err(Error::Unavailable);
            }
            bytes.extend_from_slice(&chunk);
        }
        serde_json::from_slice(&bytes).map_err(|_| Error::Unavailable)
    }

    async fn resolve(
        &self,
        access: &str,
        refresh: &str,
        hint: Claims,
    ) -> Result<(Verified, Option<Tokens>), Error> {
        let rotated = if hint.exp <= OffsetDateTime::now_utc().unix_timestamp() + 60 {
            Some(self.refresh(refresh).await?)
        } else {
            None
        };
        let current = rotated.as_ref().map_or(access, |v| v.access_token.as_str());
        let verified = self.validate(current).await?;
        if verified.session_id != hint.session_id || verified.user_id != hint.sub {
            return Err(Error::Unauthorized);
        }
        Ok((verified, rotated))
    }

    pub async fn retire_previous(&self, tokens: &Tokens, replacement: Uuid) -> Result<(), Error> {
        let hint = claims(&tokens.access_token)?;
        if hint.session_id == replacement {
            return Ok(());
        }
        let (previous, _) = self
            .resolve(&tokens.access_token, &tokens.refresh_token, hint)
            .await?;
        self.logout(&previous.access_token).await
    }

    async fn refresh(&self, token: &str) -> Result<Tokens, Error> {
        self.request(
            self.client
                .post(format!("{}/token?grant_type=refresh_token", self.url))
                .json(&json!({"refresh_token":token})),
        )
        .await
    }

    pub async fn logout(&self, access: &str) -> Result<(), Error> {
        self.send(
            self.client
                .post(format!("{}/logout?scope=local", self.url))
                .bearer_auth(access),
        )
        .await
        .map(|_| ())
    }

    // Supabase Auth validates the exact bearer, including its signature and
    // expiration. The database checks the live session on every operation.
    pub(crate) async fn validate(&self, access: &str) -> Result<Verified, Error> {
        let user: User = self
            .request(
                self.client
                    .get(format!("{}/user", self.url))
                    .bearer_auth(access),
            )
            .await?;
        let verified = claims(access)?;
        if verified.sub != user.id
            || verified.exp <= OffsetDateTime::now_utc().unix_timestamp()
            || !user.factors.iter().any(Factor::verified_totp)
        {
            return Err(Error::Unauthorized);
        }
        Ok(Verified {
            user_id: user.id,
            session_id: verified.session_id,
            access_token: access.to_owned(),
        })
    }

    // No browser received this grant. If Auth is down, preserve the original
    // denial and let Supabase expire the orphaned session.
    pub async fn discard_grant(&self, access: &str) {
        if let Err(Error::Unavailable | Error::Throttled) = self.logout(access).await {
            tracing::warn!("could not revoke an undelivered Auth grant");
        }
    }

    pub async fn login(&self, login: &Login) -> Result<(Verified, Tokens), Error> {
        if !(1..=254).contains(&login.email.len())
            || !(1..=1024).contains(&login.password.len())
            || login.totp.len() != 6
            || !login.totp.bytes().all(|b| b.is_ascii_digit())
        {
            return Err(Error::InvalidInput);
        }
        let first: Grant = self
            .request(
                self.client
                    .post(format!("{}/token?grant_type=password", self.url))
                    .json(&json!({"email":login.email, "password":login.password})),
            )
            .await?;
        let result = self.verify_factor(&first, &login.totp).await;
        if result.is_err() {
            self.discard_grant(&first.tokens.access_token).await;
        }
        result
    }

    async fn verify_factor(&self, first: &Grant, totp: &str) -> Result<(Verified, Tokens), Error> {
        let factor_id = first
            .user
            .factors
            .iter()
            .find(|f| f.verified_totp())
            .ok_or(Error::Unauthorized)?
            .id;
        let factor_url = format!("{}/factors/{factor_id}", self.url);
        let challenge: Challenge = self
            .request(
                self.client
                    .post(format!("{factor_url}/challenge"))
                    .bearer_auth(&first.tokens.access_token)
                    .json(&json!({})),
            )
            .await?;
        let second: Grant = self
            .request(
                self.client
                    .post(format!("{factor_url}/verify"))
                    .bearer_auth(&first.tokens.access_token)
                    .json(&json!({"challenge_id":challenge.id, "code":totp})),
            )
            .await?;

        let verified = self.validate(&second.tokens.access_token).await?;
        if first.user.id != verified.user_id
            || second.user.id != verified.user_id
            || !second
                .user
                .factors
                .iter()
                .any(|f| f.id == factor_id && f.verified_totp())
        {
            return Err(Error::Unauthorized);
        }
        Ok((verified, second.tokens))
    }
}
