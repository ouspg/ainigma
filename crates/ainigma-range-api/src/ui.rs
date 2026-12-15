//! Take one bounded snapshot of the trusted Astro build at startup. No request
//! path reaches the filesystem and replacing a file cannot change a live page.
use std::{io, path::Path};

use axum::{Router, body::Bytes, http::header, routing::get};
use rustix::fs::{Dir, Mode, OFlags, openat};

use crate::{
    App,
    files::{directory, read},
};

const MAX_BUILD_SIZE: u64 = 8 * 1024 * 1024;
const MAX_ENTRIES: usize = 128;
const CSP: &str = "default-src 'self'; base-uri 'none'; frame-ancestors 'none'; object-src 'none'; form-action 'self'";

fn invalid() -> io::Error {
    io::Error::other("invalid static UI build")
}

fn asset(router: Router<App>, path: &str, content_type: &'static str, bytes: Bytes) -> Router<App> {
    router.route(
        path,
        get(move || async move {
            (
                [
                    (header::CONTENT_TYPE, content_type),
                    (header::CONTENT_SECURITY_POLICY, CSP),
                    (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
                    (header::REFERRER_POLICY, "no-referrer"),
                ],
                bytes,
            )
        }),
    )
}

pub fn load(root: &Path) -> io::Result<Router<App>> {
    let root = directory(root)?;
    let mut remaining = MAX_BUILD_SIZE;
    let index = read(&root, "index.html", &mut remaining)?;
    let mut router = asset(Router::new(), "/", "text/html; charset=utf-8", index);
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
        router = asset(router, &format!("/_astro/{name}"), content_type, bytes);
    }
    Ok(router)
}
