//! Observe frames as Hyper pulls them. Nothing reads ahead, rewrites data,
//! changes body size hints or drops trailers. Only filtered previews reach stdout.

use std::{
    pin::Pin,
    sync::{Arc, OnceLock},
    task::{Context, Poll},
    time::Instant,
};

use http_body_util::combinators::BoxBody;
use hudsucker::{
    Body, Error,
    hyper::{
        HeaderMap, Request, Response, Version,
        body::{Body as HttpBody, Bytes, Frame, SizeHint},
        header::{CONTENT_ENCODING, CONTENT_TYPE},
    },
};
use percent_encoding::percent_decode_str;
use serde::Serialize;

use crate::{
    connector::{ConnectionInfo, UpstreamDetails},
    duration_ms,
    trace_policy::{
        contains_secret, secret_or_reflection, sensitive_body, sensitive_query_name, visible_header,
    },
};

const BODY_LIMIT: usize = 8192;
const REDACTED: &str = "[redacted]";

fn http_version(version: Version) -> Option<&'static str> {
    match version {
        Version::HTTP_09 => Some("HTTP/0.9"),
        Version::HTTP_10 => Some("HTTP/1.0"),
        Version::HTTP_11 => Some("HTTP/1.1"),
        Version::HTTP_2 => Some("HTTP/2"),
        Version::HTTP_3 => Some("HTTP/3"),
        _ => None,
    }
}

#[derive(Debug, Clone, Serialize)]
pub(crate) struct ResponseObservation {
    #[serde(skip_serializing_if = "Option::is_none")]
    response_http_version: Option<&'static str>,
    pub response_headers_ms: u64,
    #[serde(flatten)]
    upstream: Option<UpstreamDetails>,
}

impl ResponseObservation {
    pub fn new(response: &Response<Body>, started: Instant) -> Self {
        Self {
            response_http_version: http_version(response.version()),
            response_headers_ms: duration_ms(started.elapsed()),
            upstream: response
                .extensions()
                .get::<ConnectionInfo>()
                .map(|connection| connection.observe(started, response.version())),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
struct Header {
    name: String,
    value: String,
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "snake_case")]
enum Unavailable {
    Binary,
    Encoded,
    Incomplete,
    Filtered,
}

#[derive(Debug, Clone, Serialize)]
pub struct HttpDetails {
    url: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    request_http_version: Option<&'static str>,
    #[serde(flatten)]
    response: Option<ResponseObservation>,
    request_headers: Vec<Header>,
    response_headers: Vec<Header>,
    request_headers_truncated: bool,
    response_headers_truncated: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    request_body: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    response_body: Option<String>,
    request_body_truncated: bool,
    response_body_truncated: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    request_body_unavailable: Option<Unavailable>,
    #[serde(skip_serializing_if = "Option::is_none")]
    response_body_unavailable: Option<Unavailable>,
}

#[derive(Default)]
struct Prefix {
    bytes: Vec<u8>,
    completed: Option<Instant>,
    total: u64,
}

type Complete = Box<dyn FnOnce(Prefix) + Send + Sync>;

struct Tap {
    inner: Body,
    prefix: Prefix,
    done: Option<Complete>,
}

fn observe(body: &mut Body, done: impl FnOnce(Prefix) + Send + Sync + 'static) {
    if body.is_end_stream() {
        done(Prefix {
            completed: Some(Instant::now()),
            ..Prefix::default()
        });
        return;
    }
    let inner = std::mem::replace(body, Body::empty());
    *body = Body::from(BoxBody::new(Tap {
        inner,
        prefix: Prefix::default(),
        done: Some(Box::new(done)),
    }));
}

impl HttpBody for Tap {
    type Data = Bytes;
    type Error = Error;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Bytes>, Error>>> {
        let frame = Pin::new(&mut self.inner).poll_frame(cx);
        if let Poll::Ready(value) = &frame {
            if let Some(Ok(frame)) = value
                && let Some(data) = frame.data_ref()
            {
                let prefix = &mut self.prefix;
                prefix.total = prefix.total.saturating_add(data.len() as u64);
                // Keep a small lookahead to recognize secrets and UTF-8 crossing the limit.
                let take = data.len().min(BODY_LIMIT + 512 - prefix.bytes.len());
                prefix.bytes.extend_from_slice(&data[..take]);
            }
            if value.is_none() || (matches!(value, Some(Ok(_))) && self.inner.is_end_stream()) {
                self.prefix.completed.get_or_insert_with(Instant::now);
            }
        }
        frame
    }

    fn is_end_stream(&self) -> bool {
        self.inner.is_end_stream()
    }

    fn size_hint(&self) -> SizeHint {
        self.inner.size_hint()
    }
}

impl Drop for Tap {
    fn drop(&mut self) {
        if let Some(done) = self.done.take() {
            done(std::mem::take(&mut self.prefix));
        }
    }
}

#[derive(Clone, Default)]
struct Head {
    headers: Vec<Header>,
    truncated: bool,
    media: String,
    encoded: bool,
}

// Hold a small, short-lived set of credentials so a server echoing a cookie
// or bearer token under an innocent-looking key cannot expose it in the trace.
#[derive(Clone, Default)]
struct Secrets(Vec<String>);

impl Secrets {
    fn remember(&mut self, value: &str) -> Option<()> {
        if value.is_empty() {
            return Some(());
        }
        if self.0.len() >= 32 || value.len() > 512 {
            return None;
        }
        self.0.push(value.to_owned());
        Some(())
    }

    fn matches(&self, value: &str) -> bool {
        secret_or_reflection(value, &self.0)
    }

    fn url(&mut self, url: &str) -> Option<String> {
        if url.len() > 4096 || url.contains(['#', '\\']) || url.chars().any(char::is_whitespace) {
            return None;
        }
        let Some((base, query)) = url.split_once('?') else {
            return Some(url.to_owned());
        };
        let mut result = format!("{base}?");
        for (index, pair) in query.split('&').enumerate() {
            if index != 0 {
                result.push('&');
            }
            let (name, value) = pair.split_once('=').unwrap_or((pair, ""));
            let decoded = percent_decode_str(name).decode_utf8().ok()?;
            let form_value = value.replace('+', " ");
            if sensitive_query_name(&decoded) || self.matches(&form_value) {
                self.remember(&percent_decode_str(&form_value).decode_utf8_lossy())?;
                result.push_str(name);
                result.push('=');
                result.push_str(REDACTED);
            } else {
                result.push_str(pair);
            }
        }
        (result.len() <= 4096).then_some(result)
    }

    fn head(&mut self, headers: &HeaderMap) -> Option<Head> {
        let mut head = Head {
            media: headers
                .get(CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("")
                .split(';')
                .next()
                .unwrap_or("")
                .trim()
                .to_ascii_lowercase(),
            encoded: headers
                .get_all(CONTENT_ENCODING)
                .iter()
                .any(|v| !v.as_bytes().eq_ignore_ascii_case(b"identity")),
            ..Head::default()
        };
        for (name, value) in headers {
            let name = name.as_str();
            if name == "x-ainigma-ticket" {
                continue;
            }
            if sensitive_query_name(name) {
                let raw = value.to_str().ok()?;
                if matches!(name, "cookie" | "set-cookie") {
                    let count = if name == "cookie" { usize::MAX } else { 1 };
                    for cookie in raw.split(';').take(count) {
                        let value = cookie.split_once('=').map_or(cookie, |(_, v)| v);
                        self.remember(value.trim().trim_matches('"'))?;
                    }
                } else {
                    self.remember(raw.split_once(' ').map_or(raw, |(_, v)| v.trim()))?;
                }
            }
            if head.headers.len() == 32 || name.len() > 128 || contains_secret(name) {
                head.truncated = true;
                continue;
            }
            let value = value.to_str().unwrap_or(REDACTED);
            head.truncated |= value.len() > 512;
            let visible =
                visible_header(name) && value.len() <= 512 && !value.chars().any(char::is_control);
            head.headers.push(Header {
                name: name.to_owned(),
                value: if visible { value } else { REDACTED }.to_owned(),
            });
        }
        Some(head)
    }

    fn body(&self, head: &Head, prefix: Option<&Prefix>) -> Result<(String, bool), Unavailable> {
        let Some(prefix) = prefix.filter(|v| v.completed.is_some()) else {
            return Err(Unavailable::Incomplete);
        };
        if prefix.total == 0 {
            return Ok((String::new(), false));
        }
        if head.encoded {
            return Err(Unavailable::Encoded);
        }
        let media = head.media.as_str();
        let json = media == "application/json" || media.ends_with("+json");
        if !(json
            || media.is_empty()
            || media.starts_with("text/")
            || media.ends_with("+xml")
            || matches!(
                media,
                "application/xml" | "application/javascript" | "application/x-www-form-urlencoded"
            ))
        {
            return Err(Unavailable::Binary);
        }
        let truncated = prefix.total > BODY_LIMIT as u64;
        let text = match std::str::from_utf8(&prefix.bytes) {
            Ok(text) => text,
            Err(error) if truncated && error.error_len().is_none() => {
                std::str::from_utf8(&prefix.bytes[..error.valid_up_to()])
                    .map_err(|_| Unavailable::Binary)?
            }
            Err(_) => return Err(Unavailable::Binary),
        };
        if text
            .chars()
            .any(|ch| ch.is_control() && !matches!(ch, '\t' | '\r' | '\n'))
        {
            return Err(Unavailable::Binary);
        }
        let preview = &text[..text.floor_char_boundary(BODY_LIMIT.min(text.len()))];
        if sensitive_body(text, json, &self.0)
            || (truncated && sensitive_body(preview, json, &self.0))
        {
            return Err(Unavailable::Filtered);
        }
        Ok((preview.to_owned(), truncated))
    }
}

#[derive(Clone)]
pub(crate) struct RequestCapture {
    url: String,
    request_http_version: Option<&'static str>,
    request: Head,
    body: Arc<OnceLock<Prefix>>,
    secrets: Secrets,
}

impl RequestCapture {
    pub fn start(request: &mut Request<Body>) -> Option<Self> {
        let mut secrets = Secrets::default();
        let request_head = secrets.head(request.headers())?;
        let url = secrets.url(&request.uri().to_string())?;
        let body = Arc::new(OnceLock::new());
        let sink = body.clone();
        observe(request.body_mut(), move |prefix| {
            let _ = sink.set(prefix);
        });
        Some(Self {
            url,
            request_http_version: http_version(request.version()),
            request: request_head,
            body,
            secrets,
        })
    }

    pub fn response(
        mut self,
        response: &mut Response<Body>,
        observation: ResponseObservation,
        done: impl FnOnce(Option<Box<HttpDetails>>, u64, Instant) + Send + Sync + 'static,
    ) {
        let head = self.secrets.head(response.headers());
        observe(response.body_mut(), move |prefix| {
            // Stop the clock at the last frame (or cancellation), before filtering.
            let ended = prefix.completed.unwrap_or_else(Instant::now);
            let details = head.and_then(|head| self.finish(head, Some(observation), Some(&prefix)));
            done(details, prefix.total, ended);
        });
    }

    pub fn failed(self) -> Option<Box<HttpDetails>> {
        self.finish(Head::default(), None, None)
    }

    pub fn observed_bytes(&self) -> Option<u64> {
        self.body.get().map(|prefix| prefix.total)
    }

    pub fn incomplete(
        mut self,
        response: &Response<Body>,
        observation: ResponseObservation,
    ) -> Option<Box<HttpDetails>> {
        let head = self.secrets.head(response.headers())?;
        self.finish(head, Some(observation), None)
    }

    fn finish(
        mut self,
        mut response: Head,
        observation: Option<ResponseObservation>,
        prefix: Option<&Prefix>,
    ) -> Option<Box<HttpDetails>> {
        if self.secrets.matches(&self.url) {
            return None;
        }
        for header in self.request.headers.iter_mut().chain(&mut response.headers) {
            if self.secrets.matches(&header.value) {
                header.value = REDACTED.to_owned();
            }
        }
        let request = self.secrets.body(&self.request, self.body.get());
        let response_body = self.secrets.body(&response, prefix);
        Some(Box::new(HttpDetails {
            url: self.url,
            request_http_version: self.request_http_version,
            response: observation,
            request_headers: self.request.headers,
            response_headers: response.headers,
            request_headers_truncated: self.request.truncated,
            response_headers_truncated: response.truncated,
            request_body_truncated: request.as_ref().is_ok_and(|(_, truncated)| *truncated),
            response_body_truncated: response_body
                .as_ref()
                .is_ok_and(|(_, truncated)| *truncated),
            request_body_unavailable: request.as_ref().err().copied(),
            response_body_unavailable: response_body.as_ref().err().copied(),
            request_body: request.ok().map(|(text, _)| text),
            response_body: response_body.ok().map(|(text, _)| text),
        }))
    }
}

#[cfg(test)]
mod tests {
    use http_body_util::{BodyExt, StreamBody};
    use hudsucker::futures::stream;
    use tokio::sync::oneshot;

    use super::*;

    #[tokio::test]
    async fn forwards_frames_trailers_and_duplicate_headers_while_bounding_diagnostics() {
        let mut req = Request::builder()
            .uri("https://target.test/upload?first=a&first=b&access%5fkey=hidden-query")
            .header("content-type", "application/json")
            .header("cookie", "foo=private-cookie")
            .header("authorization", "Bearer private-value")
            .body(Body::from(r#"{"task":42}"#))
            .unwrap();
        let size = req.body().size_hint().exact();
        let capture = RequestCapture::start(&mut req).unwrap();
        assert_eq!(size, req.body().size_hint().exact());
        assert_eq!(
            req.into_body().collect().await.unwrap().to_bytes(),
            r#"{"task":42}"#
        );
        let mut trailers = HeaderMap::new();
        trailers.insert("x-result", "ok".parse().unwrap());
        let frames: Vec<Result<Frame<Bytes>, Error>> = vec![
            Ok(Frame::data(Bytes::from("a".repeat(8191)))),
            Ok(Frame::data(Bytes::from_static("é🙂".as_bytes()))),
            Ok(Frame::trailers(trailers.clone())),
        ];
        let mut res = Response::builder()
            .header("content-type", "text/plain")
            .header("set-cookie", "foo=private-response")
            .header("set-cookie", "bar=private-other")
            .body(Body::from(StreamBody::new(stream::iter(frames))))
            .unwrap();
        let (tx, mut rx) = oneshot::channel();
        let observation = ResponseObservation::new(&res, Instant::now());
        capture.response(&mut res, observation, move |details, bytes, _| {
            tx.send((details, bytes)).unwrap();
        });
        assert!(rx.try_recv().is_err(), "capture must not read ahead");
        let body = res.into_body().collect().await.unwrap();
        assert_eq!(body.trailers(), Some(&trailers));
        assert_eq!(body.to_bytes(), format!("{}é🙂", "a".repeat(8191)));
        let (details, bytes) = rx.await.unwrap();
        let details = details.unwrap();
        assert_eq!(bytes, 8197);
        assert!(details.response_body_truncated);
        assert_eq!(details.response_body.as_deref().unwrap().len(), 8191);
        assert_eq!(details.request_body.as_deref(), Some(r#"{"task":42}"#));
        assert_eq!(details.response_headers.len(), 3);
        assert_eq!(
            details.url,
            "https://target.test/upload?first=a&first=b&access%5fkey=[redacted]"
        );
        let serialized = serde_json::to_string(&details).unwrap();
        assert!(!serialized.contains("private-") && !serialized.contains("hidden-query"));
    }

    #[tokio::test]
    async fn marks_unsafe_encoded_binary_and_unfinished_bodies() {
        for (text, media, encoding, expected) in [
            (
                r#"{"nested":[{"p\u0061ssword":"hidden"}]}"#,
                "application/json",
                "identity",
                "filtered",
            ),
            (
                r#"{"note":"\u0066lag{abcdef}"}"#,
                "application/json",
                "identity",
                "filtered",
            ),
            (
                "foo=visible&access%5Ftoken=hidden",
                "application/x-www-form-urlencoded",
                "identity",
                "filtered",
            ),
            ("reflected-secret", "text/plain", "identity", "filtered"),
            ("encoded", "text/plain", "gzip", "encoded"),
            ("binary", "image/png", "identity", "binary"),
            ("data\0", "text/plain", "identity", "binary"),
        ] {
            let mut req = Request::builder()
                .uri("https://target.test/")
                .header("cookie", "sid=reflected-secret")
                .body(Body::empty())
                .unwrap();
            let capture = RequestCapture::start(&mut req).unwrap();
            let mut res = Response::builder()
                .header("content-type", media)
                .header("content-encoding", encoding)
                .body(Body::from(text))
                .unwrap();
            let (tx, rx) = oneshot::channel();
            let observation = ResponseObservation::new(&res, Instant::now());
            capture.response(&mut res, observation, move |details, _, _| {
                tx.send(details).unwrap();
            });
            assert_eq!(res.into_body().collect().await.unwrap().to_bytes(), text);
            let details = serde_json::to_value(rx.await.unwrap()).unwrap();
            assert_eq!(details["response_body_unavailable"], expected);
            assert!(details.get("response_body").is_none());
        }

        let mut req = Request::builder()
            .uri("https://target.test/")
            .body(Body::empty())
            .unwrap();
        let capture = RequestCapture::start(&mut req).unwrap();
        let mut res = Response::new(Body::from("unread"));
        let (tx, rx) = oneshot::channel();
        let observation = ResponseObservation::new(&res, Instant::now());
        capture.response(&mut res, observation, move |details, _, _| {
            tx.send(details).unwrap();
        });
        drop(res);
        let details = serde_json::to_value(rx.await.unwrap()).unwrap();
        assert_eq!(details["response_body_unavailable"], "incomplete");
    }

    #[test]
    fn header_bounds_omit_internal_ticket_and_report_truncation() {
        let mut request = Request::builder()
            .uri("https://target.test/")
            .header("x-ainigma-ticket", "never-shown")
            .header("user-agent", "a".repeat(513));
        for n in 0..40 {
            request = request.header(format!("x-extra-{n}"), "never-shown");
        }
        let mut request = request.body(Body::empty()).unwrap();
        let details = RequestCapture::start(&mut request)
            .unwrap()
            .failed()
            .unwrap();
        assert_eq!(details.request_headers.len(), 32);
        assert!(details.request_headers_truncated);
        assert!(
            !serde_json::to_string(&details)
                .unwrap()
                .contains("never-shown")
        );
        assert!(matches!(
            details.response_body_unavailable,
            Some(Unavailable::Incomplete)
        ));
    }
}
