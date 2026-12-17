//! Private sidecar protocol. Only completed, inspectable exchanges may include
//! filtered diagnostic content. The runner separates it from scoring metadata.

use serde::Serialize;
use tokio::sync::mpsc;

use crate::{capture::HttpDetails, routes::RouteClass};

pub const EVENT_VERSION: u8 = 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum HttpOutcome {
    Success,
    HttpError,
    TransportFailure,
    Timeout,
    Cancelled,
    Denied,
    Unknown,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum ProxyEvent {
    Ready {
        version: u8,
        listen: String,
    },
    HttpStart {
        version: u8,
        attempt_id: String,
        route: RouteClass,
        method: &'static str,
        #[serde(skip_serializing_if = "Option::is_none")]
        host: Option<String>,
        mitm: bool,
    },
    HttpEnd {
        version: u8,
        attempt_id: String,
        route: RouteClass,
        method: &'static str,
        #[serde(skip_serializing_if = "Option::is_none")]
        host: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        status: Option<u16>,
        outcome: HttpOutcome,
        duration_ms: u64,
        #[serde(skip_serializing_if = "Option::is_none")]
        request_bytes: Option<u64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        response_bytes: Option<u64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        http_details: Option<Box<HttpDetails>>,
    },
}

impl ProxyEvent {
    pub fn ready(listen: impl Into<String>) -> Self {
        Self::Ready {
            version: EVENT_VERSION,
            listen: listen.into(),
        }
    }
}

#[derive(Clone)]
pub struct EventSink {
    tx: mpsc::Sender<ProxyEvent>,
}

impl EventSink {
    pub fn new(tx: mpsc::Sender<ProxyEvent>) -> Self {
        Self { tx }
    }

    pub async fn send(&self, event: ProxyEvent) {
        // A closed receiver means the runner went away; the proxy must still
        // serve in-flight traffic and shut down through its normal signal.
        let _ = self.tx.send(event).await;
    }

    // Reserve before polling the response. Completion can then publish from
    // Body::drop without blocking the executor or spawning unbounded tasks.
    pub fn try_reserve(&self) -> Option<mpsc::OwnedPermit<ProxyEvent>> {
        // Long-lived streams must leave room for ordinary lifecycle events.
        if self.tx.capacity() <= self.tx.max_capacity() / 2 {
            return None;
        }
        self.tx.clone().try_reserve_owned().ok()
    }
}

/// Serializes events as bounded JSON Lines to stdout. `ready` is written and
/// flushed by the caller before the accept loop begins.
pub fn spawn_writer(
    mut rx: mpsc::Receiver<ProxyEvent>,
) -> tokio::task::JoinHandle<std::io::Result<()>> {
    tokio::spawn(async move {
        use tokio::io::{AsyncWriteExt, BufWriter};
        let mut out = BufWriter::new(tokio::io::stdout());
        while let Some(event) = rx.recv().await {
            let mut line = serde_json::to_vec(&event)
                .map_err(|_| std::io::Error::other("event serialization failed"))?;
            line.push(b'\n');
            out.write_all(&line).await?;
            out.flush().await?;
        }
        out.flush().await
    })
}

/// Write the single ready record before the writer task starts consuming.
pub async fn write_ready(listen: &str) -> std::io::Result<()> {
    use tokio::io::AsyncWriteExt;
    let mut line = serde_json::to_vec(&ProxyEvent::ready(listen))
        .map_err(|_| std::io::Error::other("event serialization failed"))?;
    line.push(b'\n');
    let mut out = tokio::io::stdout();
    out.write_all(&line).await?;
    out.flush().await
}
