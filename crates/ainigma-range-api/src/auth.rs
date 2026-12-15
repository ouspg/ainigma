use std::time::Duration;

use ainigma_range_api::{COOKIE, hex_digest};
use axum::{
    extract::FromRequestParts,
    http::{HeaderMap, HeaderValue, Method, StatusCode, header, request::Parts},
};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use reqwest::{Client, RequestBuilder};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::json;
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use uuid::Uuid;

use crate::{App, error::Error, model::Login};

pub const CSRF: &str = "x-csrf-token";

pub fn new_token() -> Result<String, Error> {
    let mut random = [0; 32];
    getrandom::fill(&mut random).map_err(|_| Error::Internal)?;
    Ok(format!("rs_{}", base16ct::lower::encode_string(&random)))
}

// A separate domain prevents a CSRF proof from becoming a session verifier.
pub fn csrf(token: &str) -> String {
    let hash = Sha256::new()
        .chain_update(b"range-csrf-v1:")
        .chain_update(token)
        .finalize();
    // Let the HTTPS proxy identify our proof without reserving an
    // application's own X-CSRF-Token header or digest format.
    format!("rc_{}", base16ct::lower::encode_string(&hash))
}

pub fn cookie(token: Option<&str>) -> Result<HeaderValue, Error> {
    let value = format!(
        "{COOKIE}={}; Path=/; Secure; HttpOnly; SameSite=Strict{}",
        token.unwrap_or_default(),
        if token.is_none() { "; Max-Age=0" } else { "" },
    );
    let mut header = HeaderValue::from_str(&value).map_err(|_| Error::Internal)?;
    header.set_sensitive(true);
    Ok(header)
}

fn single<'a>(headers: &'a HeaderMap, name: &str) -> Result<Option<&'a str>, Error> {
    ainigma_range_api::single(headers, name).map_err(|_| Error::InvalidInput)
}

fn session(headers: &HeaderMap) -> Result<Option<&str>, Error> {
    let mut token = None;
    for cookie in single(headers, "cookie")?.unwrap_or_default().split(';') {
        if let Some((COOKIE, value)) = cookie.trim().split_once('=')
            && (token.replace(value).is_some()
                || !value.strip_prefix("rs_").is_some_and(hex_digest))
        {
            return Err(Error::Unauthorized);
        }
    }
    Ok(token)
}

pub struct LoginOrigin(pub Option<String>);

impl FromRequestParts<App> for LoginOrigin {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        let headers = &parts.headers;
        if single(headers, "origin")? != Some(app.origin.as_str())
            || headers.contains_key(header::AUTHORIZATION)
        {
            return Err(Error::Forbidden);
        }
        Ok(Self(session(headers)?.map(str::to_owned)))
    }
}

// These extractors enforce credential type and browser protections. PostgreSQL
// validates the credential and live permissions in the operation's transaction.
pub struct Operator(pub String);
pub struct Agent(pub String);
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

impl FromRequestParts<App> for OperatorOrAgent {
    type Rejection = Error;

    async fn from_request_parts(parts: &mut Parts, app: &App) -> Result<Self, Error> {
        let headers = &parts.headers;
        let origin = single(headers, "origin")?;
        if origin.is_some_and(|origin| origin != app.origin) {
            return Err(Error::Forbidden);
        }
        match (session(headers)?, single(headers, "authorization")?) {
            (Some(token), None) => {
                let proof = single(headers, CSRF)?;
                if (requires_csrf(&parts.method) && (origin.is_none() || proof.is_none()))
                    || proof.is_some_and(|proof| {
                        !bool::from(csrf(token).as_bytes().ct_eq(proof.as_bytes()))
                    })
                {
                    return Err(Error::Forbidden);
                }
                Ok(Self::Operator(Operator(token.to_owned())))
            }
            (None, Some(header)) => {
                let key = header.strip_prefix("Bearer ").ok_or(Error::Unauthorized)?;
                if !key.strip_prefix("ra_").is_some_and(hex_digest) {
                    return Err(Error::Unauthorized);
                }
                Ok(Self::Agent(Agent(key.to_owned())))
            }
            _ => Err(Error::Unauthorized),
        }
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
struct Grant {
    access_token: String,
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
}

#[derive(Serialize)]
pub struct VerifiedSession<'a> {
    pub user_id: Uuid,
    session_id: Uuid,
    factor_id: Uuid,
    previous_token: Option<&'a str>,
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

    async fn request<T: DeserializeOwned>(&self, request: RequestBuilder) -> Result<T, Error> {
        let mut response = request
            .header("apikey", self.key.clone())
            .send()
            .await
            .map_err(|_| Error::Unavailable)?;
        match response.status() {
            StatusCode::TOO_MANY_REQUESTS => return Err(Error::Throttled),
            status if status.is_client_error() => return Err(Error::Unauthorized),
            status if status.is_success() => {}
            _ => return Err(Error::Unavailable),
        }
        let mut bytes = Vec::new();
        while let Some(chunk) = response.chunk().await.map_err(|_| Error::Unavailable)? {
            if bytes.len() + chunk.len() > 64 * 1024 {
                return Err(Error::Unavailable);
            }
            bytes.extend_from_slice(&chunk);
        }
        serde_json::from_slice(&bytes).map_err(|_| Error::Unavailable)
    }

    pub async fn verify<'a>(
        &self,
        login: &Login,
        previous_token: Option<&'a str>,
    ) -> Result<VerifiedSession<'a>, Error> {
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
                    .bearer_auth(&first.access_token)
                    .json(&json!({})),
            )
            .await?;
        let second: Grant = self
            .request(
                self.client
                    .post(format!("{factor_url}/verify"))
                    .bearer_auth(&first.access_token)
                    .json(&json!({"challenge_id":challenge.id, "code":login.totp})),
            )
            .await?;

        // Ask the configured Auth service to authenticate this exact access token
        // before reading its session_id. Neither token comes from the caller.
        let user: User = self
            .request(
                self.client
                    .get(format!("{}/user", self.url))
                    .bearer_auth(&second.access_token),
            )
            .await?;
        let claims: Claims = payload(&second.access_token).ok_or(Error::Unauthorized)?;
        if claims.aal != "aal2"
            || claims.sub != user.id
            || first.user.id != user.id
            || second.user.id != user.id
            || !user
                .factors
                .iter()
                .any(|f| f.id == factor_id && f.verified_totp())
        {
            return Err(Error::Unauthorized);
        }
        Ok(VerifiedSession {
            user_id: user.id,
            session_id: claims.session_id,
            factor_id,
            previous_token,
        })
    }
}
