//! Short-lived loopback redirect for a single owner-initiated browser flow.
use std::{
    num::NonZeroU16,
    sync::{Arc, Mutex},
    time::Duration,
};

use ainigma_range_api::{http, single};
use axum::{
    Router,
    extract::State,
    http::{HeaderMap, HeaderValue, Method, StatusCode, Uri, header},
    response::{Html, IntoResponse, Redirect, Response},
};
use oauth2::url::form_urlencoded;
use secrecy::SecretString;
use subtle::ConstantTimeEq;
use tokio::{
    net::TcpListener,
    sync::Notify,
    task::JoinSet,
    time::{Instant, sleep_until, timeout},
};

use super::{Authorization, Core, Error, Outcome, Profile, oauth::ISSUER};

const LIFETIME: Duration = Duration::from_secs(600);

enum Step {
    Continue(String),
    Callback(String),
    Finished,
}

struct Browser {
    core: Arc<Core>,
    operator: SecretString,
    flow: u64,
    authority: String,
    expires: Instant,
    authorization: Authorization,
    step: Mutex<Step>,
    finished: Notify,
}

fn random() -> Result<String, Error> {
    let mut bytes = [0; 32];
    getrandom::fill(&mut bytes).map_err(|_| Error::Internal)?;
    Ok(base16ct::lower::encode_string(&bytes))
}

pub(super) fn start(
    tasks: &mut JoinSet<()>,
    core: Arc<Core>,
    operator: SecretString,
    flow: u64,
    profile: &Profile,
    listener: TcpListener,
    browser_port: Option<NonZeroU16>,
) -> Result<String, Error> {
    let mut address = listener.local_addr().map_err(|_| Error::Unavailable)?;
    if let Some(port) = browser_port {
        address.set_port(port.get());
    }
    let path = format!("/connect/{}", random()?);
    let continuation = format!("http://{address}{path}");
    let browser = Arc::new(Browser {
        core,
        operator,
        flow,
        authority: address.to_string(),
        expires: Instant::now() + LIFETIME,
        authorization: Authorization::new(profile, address.port())?,
        step: Mutex::new(Step::Continue(path)),
        finished: Notify::new(),
    });
    tasks.spawn(serve(listener, browser));
    Ok(continuation)
}

async fn serve(listener: TcpListener, browser: Arc<Browser>) {
    let router = Router::new().fallback(handle).with_state(browser.clone());
    let mut requests = JoinSet::new();
    loop {
        tokio::select! {
            _ = sleep_until(browser.expires) => break,
            _ = browser.finished.notified() => break,
            _ = requests.join_next(), if !requests.is_empty() => (),
            accepted = listener.accept(), if requests.len() < 8 => {
                let Ok((stream, _)) = accepted else { break };
                let router = router.clone();
                requests.spawn(async move {
                    // The shared HTTP server also bounds headers and disables keepalive.
                    let _ = timeout(Duration::from_secs(50), http(stream, router)).await;
                });
            }
        }
    }
    drop(listener);
    while requests.join_next().await.is_some() {}
}

fn same(left: &str, right: &str) -> bool {
    bool::from(left.as_bytes().ct_eq(right.as_bytes()))
}

fn cookie(headers: &HeaderMap, name: &str, expected: &str) -> bool {
    let Ok(Some(cookies)) = single(headers, "cookie") else {
        return false;
    };
    let mut values = cookies.split(';').filter_map(|item| {
        let (key, value) = item.trim().split_once('=')?;
        (key == name).then_some(value)
    });
    values.next().is_some_and(|value| same(value, expected)) && values.next().is_none()
}

enum Action {
    Redirect(String),
    Exchange { code: String, client: String },
    Denied,
}

impl Browser {
    fn consume(
        &self,
        method: Method,
        uri: &Uri,
        headers: &HeaderMap,
        name: &str,
    ) -> Result<Action, StatusCode> {
        if method != Method::GET
            || uri.authority().is_some()
            || single(headers, "host")? != Some(&self.authority)
            || Instant::now() >= self.expires
        {
            return Err(StatusCode::NOT_FOUND);
        }
        let mut step = self
            .step
            .lock()
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
        match &*step {
            Step::Continue(path) if uri.query().is_none() && same(path, uri.path()) => {
                let value = random().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
                *step = Step::Callback(value.clone());
                return Ok(Action::Redirect(value));
            }
            Step::Callback(expected)
                if uri.path() == "/auth/callback" && cookie(headers, name, expected) => {}
            Step::Finished => return Err(StatusCode::NOT_FOUND),
            _ => return Err(StatusCode::BAD_REQUEST),
        }
        let mut state = None;
        let mut code = None;
        let mut client = None;
        let mut issuer = None;
        let mut denied = false;
        for (key, value) in form_urlencoded::parse(uri.query().unwrap_or_default().as_bytes()) {
            match key.as_ref() {
                "state" => {
                    if state.replace(value).is_some() {
                        return Err(StatusCode::BAD_REQUEST);
                    }
                }
                "code" => denied |= code.replace(value.into_owned()).is_some(),
                "client_id" => denied |= client.replace(value.into_owned()).is_some(),
                "iss" => denied |= value != ISSUER || issuer.replace(value).is_some(),
                "error" => denied = true,
                _ => (),
            }
        }
        if !state.is_some_and(|value| same(&value, self.authorization.state.secret())) {
            return Err(StatusCode::BAD_REQUEST);
        }
        // A provider denial consumes the transaction too. A malformed request
        // that didn't prove possession of state and cookie cannot consume it.
        *step = Step::Finished;
        self.finished.notify_one();
        let client = client.or_else(|| self.authorization.client_id.clone());
        match (code, client) {
            (Some(code), Some(client)) if !denied => Ok(Action::Exchange { code, client }),
            _ => Ok(Action::Denied),
        }
    }

    fn result(&self, outcome: Option<Outcome>) -> Response {
        let home = &self.core.home;
        let (title, detail) = match outcome {
            Some(Outcome::Connected) => return Redirect::to(home).into_response(),
            Some(Outcome::Welcome) => (
                "ChatGPT connected",
                "Operator chat with a ChatGPT model and eligible evaluations use your ChatGPT plan or credits. You can manage usage and disconnect in ChatGPT settings.",
            ),
            Some(Outcome::Disabled) => (
                "ChatGPT plan access is off",
                "To use models here, return to the catalog and enable ChatGPT plan access.",
            ),
            None => (
                "ChatGPT connection not confirmed",
                "Return to the catalog to check the connection and try again.",
            ),
        };
        Html(format!(
            r#"<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="dark"><title>Ainigma Range</title><main><h1>{title}</h1><p>{detail}</p><p><a href="{home}">Return to Models &amp; harnesses</a></p><p><a href="https://chatgpt.com/settings/usage">Manage usage</a></p></main></html>"#
        )).into_response()
    }
}

async fn handle(
    State(browser): State<Arc<Browser>>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
) -> Response {
    let name = format!("ainigma_{}", &browser.authorization.state.secret()[..16]);
    let (mut response, cookie) = match browser.consume(method, &uri, &headers, &name) {
        Err(status) => (status.into_response(), None),
        Ok(Action::Redirect(value)) => (
            Redirect::to(browser.authorization.url.as_str()).into_response(),
            Some((value, LIFETIME.as_secs())),
        ),
        Ok(action) => {
            let result = if let Action::Exchange { code, client } = action {
                // Preserve an in-progress exchange and bounded Vault commit
                // even if the browser closes before reading its result.
                let session = browser.clone();
                tokio::spawn(async move {
                    session
                        .core
                        .authorize(
                            &session.operator,
                            session.flow,
                            &session.authorization,
                            client,
                            code,
                        )
                        .await
                })
                .await
                .ok()
                .and_then(Result::ok)
            } else {
                None
            };
            (browser.result(result), Some((String::new(), 0)))
        }
    };
    let headers = response.headers_mut();
    if let Some((value, ttl)) = cookie {
        let mut cookie = HeaderValue::from_str(&format!(
            "{name}={value}; Path=/auth/callback; HttpOnly; SameSite=Lax; Max-Age={ttl}"
        ))
        .expect("hex cookie");
        cookie.set_sensitive(true);
        headers.insert(header::SET_COOKIE, cookie);
    }
    headers.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(
            "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
        ),
    );
    crate::ui::protect(State(false), response).await
}
