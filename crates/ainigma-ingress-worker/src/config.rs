use std::{net::SocketAddr, path::PathBuf, time::Duration};

use thiserror::Error;

const DEFAULT_LISTEN: &str = "127.0.0.1:31337";

#[derive(Debug, Clone)]
pub struct IngressConfig {
    pub database_url: String,
    pub listen: SocketAddr,
    pub public_authority: String,
    pub process_generation: uuid::Uuid,
    pub max_handshakes: usize,
    pub max_admissions: usize,
    pub max_backend_opens: usize,
    pub max_sessions: usize,
    pub database_connections: u32,
    pub control_database_connections: u32,
    pub database_timeout: Duration,
    pub backend_open_timeout: Duration,
}

#[derive(Debug, Error)]
pub enum ConfigError {
    #[error("{0} is required")]
    Missing(&'static str),
    #[error("invalid ingress configuration: {0}")]
    Invalid(String),
}

impl IngressConfig {
    pub fn from_env() -> Result<Self, ConfigError> {
        let database_url = required("AINIGMA_INGRESS_DATABASE_URL")?;
        let listen = value("AINIGMA_INGRESS_LISTEN", DEFAULT_LISTEN)
            .parse()
            .map_err(|_| {
                ConfigError::Invalid("AINIGMA_INGRESS_LISTEN must be a socket address".into())
            })?;
        let public_authority = required("AINIGMA_INGRESS_PUBLIC_AUTHORITY")?;
        validate_authority(&public_authority)?;
        let process_generation = std::env::var("AINIGMA_INGRESS_PROCESS_GENERATION")
            .ok()
            .map(|raw| raw.parse())
            .transpose()
            .map_err(|_| {
                ConfigError::Invalid("AINIGMA_INGRESS_PROCESS_GENERATION must be a UUID".into())
            })?
            .unwrap_or_else(uuid::Uuid::new_v4);
        let max_handshakes = bounded_usize("AINIGMA_INGRESS_MAX_HANDSHAKES", 256, 1, 16_384)?;
        let max_admissions = bounded_usize("AINIGMA_INGRESS_MAX_ADMISSIONS", 32, 1, 1_024)?;
        let max_backend_opens = bounded_usize("AINIGMA_INGRESS_MAX_BACKEND_OPENS", 64, 1, 4_096)?;
        let max_sessions = bounded_usize("AINIGMA_INGRESS_MAX_SESSIONS", 1_024, 1, 65_536)?;
        let database_connections = bounded_u32("AINIGMA_INGRESS_DATABASE_CONNECTIONS", 16, 1, 256)?;
        let control_database_connections =
            bounded_u32("AINIGMA_INGRESS_CONTROL_DATABASE_CONNECTIONS", 4, 1, 64)?;
        let database_timeout =
            bounded_duration("AINIGMA_INGRESS_DATABASE_TIMEOUT_MS", 3_000, 100, 30_000)?;
        let backend_open_timeout =
            bounded_duration("AINIGMA_INGRESS_BACKEND_TIMEOUT_MS", 5_000, 100, 30_000)?;
        Ok(Self {
            database_url,
            listen,
            public_authority,
            process_generation,
            max_handshakes,
            max_admissions,
            max_backend_opens,
            max_sessions,
            database_connections,
            control_database_connections,
            database_timeout,
            backend_open_timeout,
        })
    }
}

fn required(name: &'static str) -> Result<String, ConfigError> {
    std::env::var(name).map_err(|_| ConfigError::Missing(name))
}

fn value(name: &str, default: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| default.to_owned())
}

fn bounded_usize(
    name: &'static str,
    default: usize,
    minimum: usize,
    maximum: usize,
) -> Result<usize, ConfigError> {
    let parsed = std::env::var(name)
        .ok()
        .map(|raw| raw.parse())
        .transpose()
        .map_err(|_| ConfigError::Invalid(format!("{name} must be an integer")))?
        .unwrap_or(default);
    if !(minimum..=maximum).contains(&parsed) {
        return Err(ConfigError::Invalid(format!(
            "{name} must be between {minimum} and {maximum}"
        )));
    }
    Ok(parsed)
}

fn bounded_u32(
    name: &'static str,
    default: u32,
    minimum: u32,
    maximum: u32,
) -> Result<u32, ConfigError> {
    let parsed = bounded_usize(name, default as usize, minimum as usize, maximum as usize)?;
    Ok(parsed as u32)
}

fn bounded_duration(
    name: &'static str,
    default_millis: u64,
    minimum: u64,
    maximum: u64,
) -> Result<Duration, ConfigError> {
    let millis = std::env::var(name)
        .ok()
        .map(|raw| raw.parse())
        .transpose()
        .map_err(|_| ConfigError::Invalid(format!("{name} must be an integer")))?
        .unwrap_or(default_millis);
    if !(minimum..=maximum).contains(&millis) {
        return Err(ConfigError::Invalid(format!(
            "{name} must be between {minimum} and {maximum} milliseconds"
        )));
    }
    Ok(Duration::from_millis(millis))
}

fn validate_authority(authority: &str) -> Result<(), ConfigError> {
    if authority.is_empty()
        || authority.len() > 255
        || authority.trim() != authority
        || !authority.is_ascii()
        || authority.bytes().any(|byte| byte.is_ascii_control())
        || !authority.contains(':')
    {
        return Err(ConfigError::Invalid(
            "AINIGMA_INGRESS_PUBLIC_AUTHORITY must be an ASCII host:port authority".into(),
        ));
    }
    Ok(())
}

pub fn socket_parent(path: &std::path::Path) -> Result<PathBuf, ConfigError> {
    path.parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .map(PathBuf::from)
        .ok_or_else(|| ConfigError::Invalid("Unix socket path must have a parent directory".into()))
}

#[cfg(test)]
mod tests {
    use super::validate_authority;

    #[test]
    fn authority_is_bounded_and_explicit() {
        assert!(validate_authority("tasks.example:31337").is_ok());
        for invalid in ["", "tasks.example", " tasks.example:1", "tasks.example:1\n"] {
            assert!(validate_authority(invalid).is_err());
        }
    }
}
