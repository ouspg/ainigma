use std::{borrow::Cow, fmt, ops::Range, time::Duration};

use base64::{Engine as _, engine::general_purpose};
use sha2::{Digest as _, Sha256};
use thiserror::Error;
use tokio::io::{AsyncRead, AsyncReadExt};
use uuid::Uuid;

pub const RAW_HANDSHAKE_LIMIT: usize = 128;
pub const HTTP_HANDSHAKE_LIMIT: usize = 8 * 1024;
pub const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(5);
const TICKET_PREFIX: &[u8] = b"ain1_";
const TICKET_LENGTH: usize = 48;

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct TicketDigest([u8; 32]);

impl TicketDigest {
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

impl fmt::Debug for TicketDigest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("TicketDigest([REDACTED])")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClientProtocol {
    Raw,
    HttpConnect,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AdmissionTicket {
    Teaching(TicketDigest),
    Managed {
        digest: TicketDigest,
        expected_instance: Uuid,
    },
}

impl ClientProtocol {
    pub fn success_response(self) -> &'static [u8] {
        match self {
            Self::Raw => b"OK\n",
            Self::HttpConnect => b"HTTP/1.1 200 Connection Established\r\n\r\n",
        }
    }

    pub fn error_response(self, status: ErrorStatus) -> &'static [u8] {
        match (self, status) {
            (Self::Raw, ErrorStatus::BadRequest) => b"ERR bad_request - Malformed challenge request\n",
            (Self::Raw, ErrorStatus::Unauthorized) => b"ERR unauthorized - Ticket invalid or expired; reveal your current ticket\n",
            (Self::Raw, ErrorStatus::Busy) => b"ERR busy - Connection limit reached; close another connection or retry\n",
            (Self::Raw, ErrorStatus::Unavailable) => b"ERR unavailable - Lab unavailable; check workspace status\n",
            (Self::Raw, ErrorStatus::Restricted) => b"ERR restricted - Too many connections; check workspace for retry time\n",
            (Self::HttpConnect, ErrorStatus::BadRequest) => {
                b"HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            }
            (Self::HttpConnect, ErrorStatus::Unauthorized) => {
                b"HTTP/1.1 407 Proxy Authentication Required\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            }
            (Self::HttpConnect, ErrorStatus::Busy) => {
                b"HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            }
            (Self::HttpConnect, ErrorStatus::Unavailable) => {
                b"HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            }
            (Self::HttpConnect, ErrorStatus::Restricted) => {
                b"HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
            }
        }
    }

    pub fn restricted_response(self, retry_after: Duration) -> Vec<u8> {
        let seconds = retry_after
            .as_secs()
            .saturating_add(u64::from(retry_after.subsec_nanos() != 0))
            .max(1);
        match self {
            Self::Raw => format!("ERR restricted - Too many connections; retry in {seconds}s\n")
                .into_bytes(),
            Self::HttpConnect => format!(
                "HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\nRetry-After: {seconds}\r\nContent-Length: 0\r\n\r\n"
            )
            .into_bytes(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorStatus {
    BadRequest,
    Unauthorized,
    Busy,
    Unavailable,
    Restricted,
}

pub struct ParsedHandshake {
    protocol: ClientProtocol,
    ticket: AdmissionTicket,
    bytes: Box<[u8; HTTP_HANDSHAKE_LIMIT]>,
    payload: Range<usize>,
}

impl fmt::Debug for ParsedHandshake {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("ParsedHandshake")
            .field("protocol", &self.protocol)
            .field("ticket", &self.ticket)
            .field("early_payload_bytes", &self.payload.len())
            .finish()
    }
}

impl ParsedHandshake {
    pub fn protocol(&self) -> ClientProtocol {
        self.protocol
    }

    pub fn ticket(&self) -> AdmissionTicket {
        self.ticket
    }

    pub fn success_response(&self, remaining: Duration) -> Cow<'static, [u8]> {
        match self.ticket {
            AdmissionTicket::Managed { .. } => {
                Cow::Owned(format!("OK {}\n", remaining.as_millis()).into_bytes())
            }
            AdmissionTicket::Teaching(_) => Cow::Borrowed(self.protocol.success_response()),
        }
    }

    pub fn early_payload(&self) -> &[u8] {
        &self.bytes[self.payload.start..self.payload.end]
    }
}

#[derive(Debug, Error, Clone, Copy, PartialEq, Eq)]
pub enum HandshakeError {
    #[error("handshake timed out")]
    Timeout,
    #[error("handshake exceeded its protocol limit")]
    TooLarge(ClientProtocol),
    #[error("handshake ended before authentication completed")]
    UnexpectedEof(Option<ClientProtocol>),
    #[error("malformed challenge handshake")]
    Malformed(Option<ClientProtocol>),
    #[error("CONNECT target is not this ingress")]
    WrongAuthority,
    #[error("missing or ambiguous proxy authentication")]
    Authentication,
    #[error("request body framing is not accepted")]
    BodyFraming,
    #[error("socket read failed")]
    Io,
}

impl HandshakeError {
    pub fn protocol_hint(self) -> Option<ClientProtocol> {
        match self {
            Self::TooLarge(protocol) => Some(protocol),
            Self::UnexpectedEof(protocol) | Self::Malformed(protocol) => protocol,
            Self::WrongAuthority | Self::Authentication | Self::BodyFraming => {
                Some(ClientProtocol::HttpConnect)
            }
            Self::Timeout | Self::Io => None,
        }
    }
}

pub async fn read_handshake<R>(
    reader: &mut R,
    public_authority: &str,
) -> Result<ParsedHandshake, HandshakeError>
where
    R: AsyncRead + Unpin,
{
    match tokio::time::timeout(
        HANDSHAKE_TIMEOUT,
        read_handshake_inner(reader, public_authority),
    )
    .await
    {
        Ok(result) => result,
        Err(_) => Err(HandshakeError::Timeout),
    }
}

async fn read_handshake_inner<R>(
    reader: &mut R,
    public_authority: &str,
) -> Result<ParsedHandshake, HandshakeError>
where
    R: AsyncRead + Unpin,
{
    let mut bytes = Box::new([0_u8; HTTP_HANDSHAKE_LIMIT]);
    let mut used = 0_usize;
    loop {
        if used == HTTP_HANDSHAKE_LIMIT {
            return Err(HandshakeError::TooLarge(ClientProtocol::HttpConnect));
        }
        let read = reader
            .read(&mut bytes[used..])
            .await
            .map_err(|_| HandshakeError::Io)?;
        if read == 0 {
            return Err(HandshakeError::UnexpectedEof(protocol_hint(&bytes[..used])));
        }
        used += read;
        let input = &bytes[..used];
        match protocol_hint(input) {
            Some(ClientProtocol::Raw) => {
                if let Some(newline) = input.iter().position(|byte| *byte == b'\n') {
                    let end = newline + 1;
                    if end > RAW_HANDSHAKE_LIMIT {
                        return Err(HandshakeError::TooLarge(ClientProtocol::Raw));
                    }
                    let ticket = parse_raw_line(&input[..end])?;
                    bytes[..end].fill(0);
                    return Ok(ParsedHandshake {
                        protocol: ClientProtocol::Raw,
                        ticket,
                        bytes,
                        payload: end..used,
                    });
                }
                if used >= RAW_HANDSHAKE_LIMIT {
                    return Err(HandshakeError::TooLarge(ClientProtocol::Raw));
                }
            }
            Some(ClientProtocol::HttpConnect) => {
                if let Some(header_end) = find_subslice(input, b"\r\n\r\n") {
                    let payload_start = header_end + 4;
                    let digest = parse_connect(&input[..payload_start], public_authority)?;
                    bytes[..payload_start].fill(0);
                    return Ok(ParsedHandshake {
                        protocol: ClientProtocol::HttpConnect,
                        ticket: AdmissionTicket::Teaching(digest),
                        bytes,
                        payload: payload_start..used,
                    });
                }
            }
            None if !is_possible_prefix(input) => {
                return Err(HandshakeError::Malformed(None));
            }
            None => {}
        }
    }
}

fn protocol_hint(input: &[u8]) -> Option<ClientProtocol> {
    match input.first() {
        Some(b'A') => Some(ClientProtocol::Raw),
        Some(b'C') => Some(ClientProtocol::HttpConnect),
        _ => None,
    }
}

fn is_possible_prefix(input: &[u8]) -> bool {
    b"AINIGMA/1 ".starts_with(input) || b"CONNECT ".starts_with(input)
}

fn parse_raw_line(line: &[u8]) -> Result<AdmissionTicket, HandshakeError> {
    let line = line
        .strip_suffix(b"\n")
        .and_then(|line| line.strip_suffix(b"\r").or(Some(line)))
        .ok_or(HandshakeError::Malformed(Some(ClientProtocol::Raw)))?;
    let ticket = line
        .strip_prefix(b"AINIGMA/1 ")
        .ok_or(HandshakeError::Malformed(Some(ClientProtocol::Raw)))?;
    if let Some(managed) = ticket.strip_prefix(b"MANAGED ") {
        // Never allow a malformed instance binding to fall back to teaching admission.
        let error = HandshakeError::Malformed(Some(ClientProtocol::Raw));
        let (name, value) = std::str::from_utf8(managed)
            .map_err(|_| error)?
            .split_once(' ')
            .ok_or(error)?;
        let expected_instance = name.parse::<Uuid>().map_err(|_| error)?;
        if name != expected_instance.to_string() {
            return Err(error);
        }
        let digest = digest_ticket(value.as_bytes()).map_err(|()| error)?;
        return Ok(AdmissionTicket::Managed {
            digest,
            expected_instance,
        });
    }
    if ticket.contains(&b' ') || ticket.contains(&b'\t') {
        return Err(HandshakeError::Malformed(Some(ClientProtocol::Raw)));
    }
    digest_ticket(ticket)
        .map(AdmissionTicket::Teaching)
        .map_err(|()| HandshakeError::Authentication)
}

fn parse_connect(headers: &[u8], public_authority: &str) -> Result<TicketDigest, HandshakeError> {
    if !headers.is_ascii() || headers.contains(&0) {
        return Err(HandshakeError::Malformed(Some(ClientProtocol::HttpConnect)));
    }
    let text = std::str::from_utf8(headers)
        .map_err(|_| HandshakeError::Malformed(Some(ClientProtocol::HttpConnect)))?;
    let mut lines = text[..text.len() - 4].split("\r\n");
    let request = lines
        .next()
        .ok_or(HandshakeError::Malformed(Some(ClientProtocol::HttpConnect)))?;
    let mut request_parts = request.split(' ');
    let method = request_parts.next();
    let authority = request_parts.next();
    let version = request_parts.next();
    if method != Some("CONNECT")
        || request_parts.next().is_some()
        || !matches!(version, Some("HTTP/1.0" | "HTTP/1.1"))
    {
        return Err(HandshakeError::Malformed(Some(ClientProtocol::HttpConnect)));
    }
    if !authority.is_some_and(|value| value.eq_ignore_ascii_case(public_authority)) {
        return Err(HandshakeError::WrongAuthority);
    }

    let mut authentication = None;
    for line in lines {
        if line.is_empty() || line.starts_with([' ', '\t']) {
            return Err(HandshakeError::Malformed(Some(ClientProtocol::HttpConnect)));
        }
        let (name, value) = line
            .split_once(':')
            .ok_or(HandshakeError::Malformed(Some(ClientProtocol::HttpConnect)))?;
        let value = value.trim_matches([' ', '\t']);
        if name.eq_ignore_ascii_case("content-length")
            || name.eq_ignore_ascii_case("transfer-encoding")
        {
            return Err(HandshakeError::BodyFraming);
        }
        if name.eq_ignore_ascii_case("proxy-authorization") {
            if authentication.is_some() {
                return Err(HandshakeError::Authentication);
            }
            authentication = Some(parse_authorization(value.as_bytes())?);
        }
    }
    authentication.ok_or(HandshakeError::Authentication)
}

fn parse_authorization(value: &[u8]) -> Result<TicketDigest, HandshakeError> {
    if let Some(ticket) = value.strip_prefix(b"Bearer ") {
        return digest_ticket(ticket).map_err(|()| HandshakeError::Authentication);
    }
    let encoded = value
        .strip_prefix(b"Basic ")
        .ok_or(HandshakeError::Authentication)?;
    let mut decoded = [0_u8; 128];
    let decoded_len = general_purpose::STANDARD
        .decode_slice(encoded, &mut decoded)
        .map_err(|_| HandshakeError::Authentication)?;
    let credential = &decoded[..decoded_len];
    let result = credential
        .strip_prefix(b"ticket:")
        .ok_or(HandshakeError::Authentication)
        .and_then(|ticket| digest_ticket(ticket).map_err(|()| HandshakeError::Authentication));
    decoded.fill(0);
    result
}

fn digest_ticket(ticket: &[u8]) -> Result<TicketDigest, ()> {
    if ticket.len() != TICKET_LENGTH || !ticket.starts_with(TICKET_PREFIX) {
        return Err(());
    }
    let encoded = &ticket[TICKET_PREFIX.len()..];
    if !encoded
        .iter()
        .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
    {
        return Err(());
    }
    let mut secret = [0_u8; 32];
    let decoded = general_purpose::URL_SAFE_NO_PAD
        .decode_slice(encoded, &mut secret)
        .map_err(|_| ())?;
    if decoded != secret.len() {
        secret.fill(0);
        return Err(());
    }
    let digest = Sha256::digest(secret);
    secret.fill(0);
    Ok(TicketDigest(digest.into()))
}

fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}

#[cfg(test)]
mod tests {
    use base64::engine::general_purpose;
    use tokio::io::{AsyncWriteExt, duplex};

    use super::*;

    fn ticket() -> String {
        format!(
            "ain1_{}",
            general_purpose::URL_SAFE_NO_PAD.encode([7_u8; 32])
        )
    }

    #[tokio::test]
    async fn raw_fragmentation_and_early_binary_payload_are_preserved() {
        let (mut client, mut server) = duplex(512);
        let input = format!("AINIGMA/1 {}\r\n", ticket());
        let task = tokio::spawn(async move {
            client.write_all(&input.as_bytes()[..9]).await.unwrap();
            client.write_all(&input.as_bytes()[9..]).await.unwrap();
            client.write_all(&[0, 255, 1, 2]).await.unwrap();
        });
        let parsed = read_handshake(&mut server, "tasks.example:31337")
            .await
            .unwrap();
        task.await.unwrap();
        assert_eq!(parsed.protocol(), ClientProtocol::Raw);
        assert!(matches!(parsed.ticket(), AdmissionTicket::Teaching(_)));
        assert_eq!(&*parsed.success_response(Duration::from_secs(5)), b"OK\n");
        assert_eq!(parsed.early_payload(), &[0, 255, 1, 2]);
        assert!(!format!("{parsed:?}").contains(&ticket()));
    }

    #[tokio::test]
    async fn managed_raw_handshake_binds_the_canonical_instance_and_redacts_the_ticket() {
        let expected_instance = Uuid::new_v4();
        let request = format!("AINIGMA/1 MANAGED {expected_instance} {}\r\n", ticket());
        assert!(request.len() <= RAW_HANDSHAKE_LIMIT);
        let parsed = read_handshake(&mut request.as_bytes(), "tasks.example:31337")
            .await
            .unwrap();
        assert_eq!(
            parsed.ticket(),
            AdmissionTicket::Managed {
                digest: digest_ticket(ticket().as_bytes()).unwrap(),
                expected_instance,
            }
        );
        assert_eq!(
            &*parsed.success_response(Duration::from_micros(123_999)),
            b"OK 123\n"
        );
        assert!(parsed.early_payload().is_empty());
        assert!(!format!("{parsed:?}").contains(&ticket()));
    }

    #[tokio::test]
    async fn malformed_managed_bindings_do_not_fall_back_to_teaching() {
        let id = Uuid::from_bytes([0xab; 16]);
        for invalid in [
            format!("MANAGED {}", ticket()),
            format!("MANAGED {} {}", id.simple(), ticket()),
            format!("MANAGED {} {}", id.to_string().to_uppercase(), ticket()),
            format!("MANAGED {id}  {}", ticket()),
            format!("MANAGED {id} {} extra", ticket()),
            format!("MANAGED {id} ain1_invalid"),
            format!("MANAGED {id}\t{}", ticket()),
            format!("{id} {}", ticket()),
        ] {
            let request = format!("AINIGMA/1 {invalid}\r\n");
            let error = read_handshake(&mut request.as_bytes(), "tasks.example:31337")
                .await
                .unwrap_err();
            assert_eq!(error.protocol_hint(), Some(ClientProtocol::Raw));
            assert!(!format!("{error:?}").contains(&ticket()));
        }
    }

    #[tokio::test]
    async fn connect_basic_and_bearer_accept_only_the_configured_authority() {
        for authorization in [
            format!(
                "Basic {}",
                general_purpose::STANDARD.encode(format!("ticket:{}", ticket()))
            ),
            format!("Bearer {}", ticket()),
        ] {
            let request = format!(
                "CONNECT tasks.example:31337 HTTP/1.1\r\nProxy-Authorization: {authorization}\r\n\r\npayload"
            );
            let (mut client, mut server) = duplex(1024);
            client.write_all(request.as_bytes()).await.unwrap();
            let parsed = read_handshake(&mut server, "tasks.example:31337")
                .await
                .unwrap();
            assert_eq!(parsed.protocol(), ClientProtocol::HttpConnect);
            assert!(matches!(parsed.ticket(), AdmissionTicket::Teaching(_)));
            assert_eq!(
                &*parsed.success_response(Duration::from_secs(5)),
                b"HTTP/1.1 200 Connection Established\r\n\r\n"
            );
            assert_eq!(parsed.early_payload(), b"payload");
        }
    }

    #[tokio::test]
    async fn connect_rejects_ambiguous_authentication_and_body_framing() {
        let requests = [
            format!(
                "CONNECT tasks.example:31337 HTTP/1.1\r\nProxy-Authorization: Bearer {}\r\nProxy-Authorization: Bearer {}\r\n\r\n",
                ticket(),
                ticket()
            ),
            format!(
                "CONNECT tasks.example:31337 HTTP/1.1\r\nProxy-Authorization: Bearer {}\r\nContent-Length: 0\r\n\r\n",
                ticket()
            ),
        ];
        for request in requests {
            let (mut client, mut server) = duplex(2048);
            client.write_all(request.as_bytes()).await.unwrap();
            assert!(
                read_handshake(&mut server, "tasks.example:31337")
                    .await
                    .is_err()
            );
        }
    }

    #[test]
    fn canonical_ticket_is_required_and_debug_is_redacted() {
        let digest = digest_ticket(ticket().as_bytes()).unwrap();
        assert_eq!(digest.as_bytes().len(), 32);
        assert_eq!(format!("{digest:?}"), "TicketDigest([REDACTED])");
        assert!(digest_ticket(b"ain1_short").is_err());
        assert!(digest_ticket(format!("ain1_{}=", "a".repeat(42)).as_bytes()).is_err());
    }
}
