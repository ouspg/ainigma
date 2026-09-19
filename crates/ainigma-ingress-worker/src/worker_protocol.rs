use std::time::Duration;

use thiserror::Error;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use uuid::Uuid;

pub const WORKER_PRELUDE_LIMIT: usize = 64;
pub const WORKER_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Debug, Error, PartialEq, Eq)]
pub enum WorkerProtocolError {
    #[error("worker prelude timed out")]
    Timeout,
    #[error("worker prelude was malformed")]
    Malformed,
    #[error("worker rejected the session")]
    Rejected,
    #[error("worker transport failed")]
    Io,
}

pub async fn write_session_prelude<W>(
    writer: &mut W,
    session_id: Uuid,
) -> Result<(), WorkerProtocolError>
where
    W: AsyncWrite + Unpin,
{
    let prelude = format!("AINIGMA-WORKER/1 {session_id}\n");
    debug_assert!(prelude.len() <= WORKER_PRELUDE_LIMIT);
    writer
        .write_all(prelude.as_bytes())
        .await
        .map_err(|_| WorkerProtocolError::Io)
}

pub async fn read_session_prelude<R>(reader: &mut R) -> Result<Uuid, WorkerProtocolError>
where
    R: AsyncRead + Unpin,
{
    tokio::time::timeout(WORKER_HANDSHAKE_TIMEOUT, async {
        let line = read_bounded_line(reader).await?;
        let line = line
            .strip_suffix(b"\n")
            .and_then(|value| value.strip_suffix(b"\r").or(Some(value)))
            .ok_or(WorkerProtocolError::Malformed)?;
        let session = line
            .strip_prefix(b"AINIGMA-WORKER/1 ")
            .ok_or(WorkerProtocolError::Malformed)?;
        let session = std::str::from_utf8(session).map_err(|_| WorkerProtocolError::Malformed)?;
        session.parse().map_err(|_| WorkerProtocolError::Malformed)
    })
    .await
    .map_err(|_| WorkerProtocolError::Timeout)?
}

pub async fn read_worker_ready<R>(reader: &mut R) -> Result<(), WorkerProtocolError>
where
    R: AsyncRead + Unpin,
{
    tokio::time::timeout(WORKER_HANDSHAKE_TIMEOUT, async {
        let line = read_bounded_line(reader).await?;
        match line.as_slice() {
            b"READY\n" | b"READY\r\n" => Ok(()),
            value if value.starts_with(b"ERR ") => Err(WorkerProtocolError::Rejected),
            _ => Err(WorkerProtocolError::Malformed),
        }
    })
    .await
    .map_err(|_| WorkerProtocolError::Timeout)?
}

pub async fn write_worker_ready<W>(writer: &mut W) -> Result<(), WorkerProtocolError>
where
    W: AsyncWrite + Unpin,
{
    writer
        .write_all(b"READY\n")
        .await
        .map_err(|_| WorkerProtocolError::Io)
}

pub async fn write_worker_error<W>(writer: &mut W) -> Result<(), WorkerProtocolError>
where
    W: AsyncWrite + Unpin,
{
    writer
        .write_all(b"ERR unavailable\n")
        .await
        .map_err(|_| WorkerProtocolError::Io)
}

struct BoundedLine {
    bytes: [u8; WORKER_PRELUDE_LIMIT],
    len: usize,
}

impl BoundedLine {
    fn as_slice(&self) -> &[u8] {
        &self.bytes[..self.len]
    }
}

impl std::ops::Deref for BoundedLine {
    type Target = [u8];

    fn deref(&self) -> &Self::Target {
        self.as_slice()
    }
}

async fn read_bounded_line<R>(reader: &mut R) -> Result<BoundedLine, WorkerProtocolError>
where
    R: AsyncRead + Unpin,
{
    let mut line = BoundedLine {
        bytes: [0; WORKER_PRELUDE_LIMIT],
        len: 0,
    };
    while line.len < WORKER_PRELUDE_LIMIT {
        reader
            .read_exact(&mut line.bytes[line.len..line.len + 1])
            .await
            .map_err(|_| WorkerProtocolError::Io)?;
        let byte = line.bytes[line.len];
        line.len += 1;
        if byte == b'\n' {
            return Ok(line);
        }
    }
    Err(WorkerProtocolError::Malformed)
}

#[cfg(test)]
mod tests {
    use tokio::io::duplex;

    use super::*;

    #[tokio::test]
    async fn worker_prelude_round_trips() {
        let session = Uuid::new_v4();
        let (mut left, mut right) = duplex(128);
        let write = tokio::spawn(async move { write_session_prelude(&mut left, session).await });
        assert_eq!(read_session_prelude(&mut right).await.unwrap(), session);
        write.await.unwrap().unwrap();
    }
}
