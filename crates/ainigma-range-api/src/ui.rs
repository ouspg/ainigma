//! Take one bounded snapshot of the trusted Astro build at startup. No request
//! path reaches the filesystem and replacing a file cannot change a live page.
use std::{io, path::Path, sync::Arc};

use axum::{
    Router,
    extract::State,
    http::{HeaderValue, header},
    response::{Html, IntoResponse, Response},
    routing::{get, head},
};
use base64::{Engine as _, engine::general_purpose::STANDARD_NO_PAD};
use rustix::fs::{Dir, Mode, OFlags, openat};

use crate::{
    App,
    error::Error,
    files::{directory, read},
};

const MAX_BUILD_SIZE: u64 = 8 * 1024 * 1024;
const MAX_ENTRIES: usize = 128;
const LOCKED: &str =
    "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; object-src 'none'";

// Apply to the entire router, including API errors and unknown paths.
pub async fn protect(State(https): State<bool>, mut response: Response) -> Response {
    let headers = response.headers_mut();
    headers
        .entry(header::CONTENT_SECURITY_POLICY)
        .or_insert(HeaderValue::from_static(LOCKED));
    for (name, value) in [
        ("cache-control", "no-store"),
        ("x-content-type-options", "nosniff"),
        ("x-frame-options", "DENY"),
        ("referrer-policy", "no-referrer"),
        ("cross-origin-opener-policy", "same-origin"),
        ("cross-origin-resource-policy", "same-origin"),
        ("cross-origin-embedder-policy", "require-corp"),
        (
            "permissions-policy",
            "camera=(), microphone=(), geolocation=(), display-capture=(), payment=(), usb=()",
        ),
    ] {
        headers.insert(name, HeaderValue::from_static(value));
    }
    if https {
        headers.insert(
            header::STRICT_TRANSPORT_SECURITY,
            HeaderValue::from_static("max-age=31536000"),
        );
    }
    response
}

fn invalid() -> io::Error {
    io::Error::other("invalid static UI build")
}

fn policy(dev_host: Option<&str>) -> Result<(String, HeaderValue), Error> {
    let mut random = [0; 24];
    getrandom::fill(&mut random).map_err(|_| Error::Internal)?;
    let nonce = STANDARD_NO_PAD.encode(random);
    let mut csp = format!(
        "{LOCKED}; form-action 'self'; script-src 'nonce-{nonce}' 'strict-dynamic'; \
         font-src 'self'; img-src 'self'; style-src 'self'"
    );
    if let Some(host) = dev_host {
        // Vite injects styles and uses a same-host WebSocket for hot reload.
        csp.push_str(&format!(" 'nonce-{nonce}'; connect-src 'self' ws://{host}"));
    } else {
        csp.push_str("; connect-src 'self'");
    }
    Ok((
        nonce,
        HeaderValue::from_str(&csp).map_err(|_| Error::Internal)?,
    ))
}

// The Astro dev server requests a fresh policy without browser credentials.
pub fn development(host: &str) -> Router<App> {
    let host: Arc<str> = host.into();
    Router::new().route(
        "/",
        head(move || async move {
            policy(Some(&host)).map(|(_, csp)| [(header::CONTENT_SECURITY_POLICY, csp)])
        }),
    )
}

fn document(index: &str) -> Result<Response, Error> {
    let (nonce, csp) = policy(None)?;
    // The only template is the trusted static build. Never transform dynamic
    // HTML or confer a nonce on arbitrary inline scripts.
    let html = index.replace(
        r#"<script type="module" src="/_astro/"#,
        &format!(r#"<script nonce="{nonce}" type="module" src="/_astro/"#),
    );
    Ok(([(header::CONTENT_SECURITY_POLICY, csp)], Html(html)).into_response())
}

pub fn load(root: &Path) -> io::Result<Router<App>> {
    let root = directory(root)?;
    let mut remaining = MAX_BUILD_SIZE;
    let index = read(&root, "index.html", &mut remaining)?;
    let index: Arc<str> = std::str::from_utf8(&index).map_err(|_| invalid())?.into();
    let mut router = Router::new().route("/", get(move || async move { document(&index) }));
    let assets = openat(
        &root,
        "_astro",
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC | OFlags::NOFOLLOW,
        Mode::empty(),
    )?;
    for (count, entry) in Dir::read_from(&assets)?.enumerate() {
        let entry = entry?;
        let name = entry.file_name().to_str().map_err(|_| invalid())?;
        if matches!(name, "." | "..") {
            continue;
        }
        if count >= MAX_ENTRIES
            || name.starts_with('.')
            || !name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'))
        {
            return Err(invalid());
        }
        let content_type = match name.rsplit('.').next() {
            Some("js") => "text/javascript; charset=utf-8",
            Some("css") => "text/css; charset=utf-8",
            Some("woff2") => "font/woff2",
            Some("svg") => "image/svg+xml",
            Some("webp") => "image/webp",
            Some("png") => "image/png",
            _ => return Err(invalid()),
        };
        let bytes = read(&assets, name, &mut remaining)?;
        router = router.route(
            &format!("/_astro/{name}"),
            get(move || async move { ([(header::CONTENT_TYPE, content_type)], bytes) }),
        );
    }
    Ok(router)
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::to_bytes;

    #[tokio::test]
    async fn only_built_modules_get_the_fresh_document_nonce() {
        let index =
            r#"<script type="module" src="/_astro/app.js"></script><script>unexpected()</script>"#;
        let mut previous = String::new();
        for _ in 0..2 {
            let response = protect(State(true), document(index).into_response()).await;
            let csp = response.headers()[header::CONTENT_SECURITY_POLICY]
                .to_str()
                .unwrap();
            let nonce = csp
                .split_once("script-src 'nonce-")
                .unwrap()
                .1
                .split_once("' 'strict-dynamic'")
                .unwrap()
                .0
                .to_owned();
            assert_ne!(nonce, previous);
            assert!(!csp.contains("unsafe") && !csp.contains("ws:"));
            let body = to_bytes(response.into_body(), 512).await.unwrap();
            let html = std::str::from_utf8(&body).unwrap();
            assert!(html.contains(&format!(
                r#"<script nonce="{nonce}" type="module" src="/_astro/app.js">"#
            )));
            assert!(html.ends_with("<script>unexpected()</script>"));
            previous = nonce;
        }
    }

    #[tokio::test]
    async fn errors_are_locked_down_and_hsts_requires_https() {
        for https in [false, true] {
            let response = protect(State(https), Error::Unauthorized.into_response()).await;
            let headers = response.headers();
            assert_eq!(headers[header::CACHE_CONTROL], "no-store");
            assert_eq!(headers[header::CONTENT_SECURITY_POLICY], LOCKED);
            assert_eq!(headers[header::X_CONTENT_TYPE_OPTIONS], "nosniff");
            assert_eq!(headers[header::X_FRAME_OPTIONS], "DENY");
            assert_eq!(headers[header::REFERRER_POLICY], "no-referrer");
            assert_eq!(headers["cross-origin-opener-policy"], "same-origin");
            assert_eq!(headers["cross-origin-resource-policy"], "same-origin");
            assert_eq!(headers["cross-origin-embedder-policy"], "require-corp");
            assert!(headers.contains_key("permissions-policy"));
            assert_eq!(
                headers.contains_key(header::STRICT_TRANSPORT_SECURITY),
                https
            );
        }
    }
}
