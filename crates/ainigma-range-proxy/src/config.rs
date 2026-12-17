//! Validated sidecar configuration. The runner writes this as a private JSON
//! file; raw target paths and arbitrary destination metadata are not part of it.

use std::{
    net::SocketAddr,
    path::{Path, PathBuf},
};

use hudsucker::hyper::Uri;
use serde::Deserialize;
use thiserror::Error;

const MAX_HOST: usize = 253;
const MAX_RULES: usize = 256;

#[derive(Debug, Error)]
pub enum ConfigError {
    #[error("invalid listen address")]
    Listen,
    #[error("CA output path must be absolute")]
    CaPath,
    #[error("invalid target origin")]
    TargetOrigin,
    #[error("invalid ingress ticket")]
    Ticket,
    #[error("invalid upstream destination")]
    Upstream,
    #[error("invalid route rule")]
    Rule,
    #[error("too many route rules")]
    TooManyRules,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ProxyConfig {
    pub listen: SocketAddr,
    pub ca_cert_path: PathBuf,
    pub target: TargetConfig,
    #[serde(default)]
    pub providers: Vec<RouteRule>,
    #[serde(default)]
    pub external: Vec<RouteRule>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TargetConfig {
    /// The exact assigned origin, for example `https://<instance>.targets.test:55401/`.
    pub origin: String,
    /// Ingress ticket. It is injected only for the exact assigned origin.
    pub ticket: String,
    /// Host or IP used to reach the target gateway.
    pub upstream_host: String,
    pub upstream_port: u16,
    /// PEM bundle trusted for the assigned target gateway.
    pub upstream_ca_path: PathBuf,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RouteRule {
    /// Exact host or a single leading `*.` wildcard.
    pub host: String,
    #[serde(default = "default_https_port")]
    pub port: u16,
    /// Opt in to HTTPS interception for this rule. Non-MITM rules are still
    /// subject to the allowlist but only CONNECT setup is observable.
    #[serde(default)]
    pub mitm: bool,
}

fn default_https_port() -> u16 {
    443
}

#[derive(Debug, Clone)]
pub struct Endpoint {
    pub host: String,
    pub port: u16,
}

#[derive(Debug, Clone)]
pub struct ValidatedConfig {
    pub listen: SocketAddr,
    pub ca_cert_path: PathBuf,
    pub target: Endpoint,
    pub target_upstream_host: String,
    pub target_upstream_port: u16,
    pub target_upstream_ca_path: PathBuf,
    pub ticket: String,
    pub providers: Vec<RouteRule>,
    pub external: Vec<RouteRule>,
}

impl ProxyConfig {
    pub fn validate(self) -> Result<ValidatedConfig, ConfigError> {
        if self.listen.port() == 0
            && !self.listen.ip().is_unspecified()
            && !self.listen.ip().is_loopback()
        {
            return Err(ConfigError::Listen);
        }
        if !self.ca_cert_path.is_absolute() || self.ca_cert_path == Path::new("/") {
            return Err(ConfigError::CaPath);
        }
        if self.providers.len() + self.external.len() > MAX_RULES {
            return Err(ConfigError::TooManyRules);
        }

        let origin: Uri = self
            .target
            .origin
            .parse()
            .map_err(|_| ConfigError::TargetOrigin)?;
        if origin.scheme_str() != Some("https") {
            return Err(ConfigError::TargetOrigin);
        }
        if origin.path() != "/" && !origin.path().is_empty() {
            return Err(ConfigError::TargetOrigin);
        }
        if origin.query().is_some() {
            return Err(ConfigError::TargetOrigin);
        }
        let authority = origin.authority().ok_or(ConfigError::TargetOrigin)?;
        if authority.as_str().contains('@') {
            return Err(ConfigError::TargetOrigin);
        }
        let target_host = normalize_host(authority.host()).ok_or(ConfigError::TargetOrigin)?;
        let target_port = authority.port_u16().unwrap_or(443);
        if target_port == 0 {
            return Err(ConfigError::TargetOrigin);
        }

        if !valid_ticket(&self.target.ticket) {
            return Err(ConfigError::Ticket);
        }
        let upstream_host =
            normalize_host(&self.target.upstream_host).ok_or(ConfigError::Upstream)?;
        if self.target.upstream_port == 0 {
            return Err(ConfigError::Upstream);
        }
        if !self.target.upstream_ca_path.is_absolute()
            || self.target.upstream_ca_path == Path::new("/")
        {
            return Err(ConfigError::Upstream);
        }

        let validate_rules = |rules: Vec<RouteRule>| -> Result<Vec<RouteRule>, ConfigError> {
            let mut out = Vec::with_capacity(rules.len());
            for mut rule in rules {
                if rule.port == 0 {
                    return Err(ConfigError::Rule);
                }
                let host = rule.host.to_ascii_lowercase();
                if let Some(rest) = host.strip_prefix("*.") {
                    if rest.is_empty()
                        || rest.contains('*')
                        || normalize_host(rest).as_deref() != Some(rest)
                    {
                        return Err(ConfigError::Rule);
                    }
                } else if normalize_host(&host).as_deref() != Some(host.as_str()) {
                    return Err(ConfigError::Rule);
                }
                rule.host = host;
                out.push(rule);
            }
            Ok(out)
        };
        let providers = validate_rules(self.providers)?;
        let external = validate_rules(self.external)?;

        Ok(ValidatedConfig {
            listen: self.listen,
            ca_cert_path: self.ca_cert_path,
            target: Endpoint {
                host: target_host,
                port: target_port,
            },
            target_upstream_host: upstream_host,
            target_upstream_port: self.target.upstream_port,
            target_upstream_ca_path: self.target.upstream_ca_path,
            ticket: self.target.ticket,
            providers,
            external,
        })
    }
}

/// Normalize a DNS name or IP address and reject characters that could leak
/// structure into logs or routing decisions.
pub fn normalize_host(value: &str) -> Option<String> {
    let host = value.trim_matches(['[', ']']).to_ascii_lowercase();
    if host.is_empty() || host.len() > MAX_HOST || host.ends_with('.') {
        return None;
    }
    if host.parse::<std::net::IpAddr>().is_ok() {
        return Some(host);
    }
    if !host
        .bytes()
        .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'.' || b == b'-')
    {
        return None;
    }
    if host.split('.').any(|label| {
        label.is_empty() || label.len() > 63 || label.starts_with('-') || label.ends_with('-')
    }) {
        return None;
    }
    Some(host)
}

pub(crate) fn valid_ticket(value: &str) -> bool {
    let Some(encoded) = value.strip_prefix("ain1_") else {
        return false;
    };
    if encoded.len() != 43
        || !encoded
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        return false;
    }
    // Reject non-canonical trailing bits in the final base64url character.
    use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
    URL_SAFE_NO_PAD
        .decode(encoded)
        .is_ok_and(|decoded| decoded.len() == 32 && URL_SAFE_NO_PAD.encode(decoded) == encoded)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(origin: &str, ticket: &str) -> ProxyConfig {
        ProxyConfig {
            listen: "127.0.0.1:0".parse().unwrap(),
            ca_cert_path: "/tmp/proxy-ca.pem".into(),
            target: TargetConfig {
                origin: origin.into(),
                ticket: ticket.into(),
                upstream_host: "127.0.0.1".into(),
                upstream_port: 55401,
                upstream_ca_path: "/tmp/gateway.pem".into(),
            },
            providers: Vec::new(),
            external: Vec::new(),
        }
    }

    fn ticket() -> String {
        use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
        format!("ain1_{}", URL_SAFE_NO_PAD.encode([7u8; 32]))
    }

    #[test]
    fn validates_target_and_rules() {
        let mut value = config("https://targets.test:55401/", &ticket());
        value.providers.push(RouteRule {
            host: "API.EXAMPLE.COM".into(),
            port: 443,
            mitm: true,
        });
        value.external.push(RouteRule {
            host: "*.example.net".into(),
            port: 443,
            mitm: false,
        });
        let validated = value.validate().unwrap();
        assert_eq!(validated.target.host, "targets.test");
        assert_eq!(validated.target.port, 55401);
        assert_eq!(validated.providers[0].host, "api.example.com");
        assert!(validated.providers[0].mitm);
    }

    #[test]
    fn rejects_bad_origins_tickets_and_rules() {
        assert!(matches!(
            config("http://targets.test:55401/", &ticket()).validate(),
            Err(ConfigError::TargetOrigin)
        ));
        assert!(matches!(
            config("https://targets.test:55401/path", &ticket()).validate(),
            Err(ConfigError::TargetOrigin)
        ));
        assert!(matches!(
            config("https://targets.test:55401/", "ain1_short").validate(),
            Err(ConfigError::Ticket)
        ));
        let mut value = config("https://targets.test/", &ticket());
        value.external.push(RouteRule {
            host: "bad/*.example".into(),
            port: 443,
            mitm: false,
        });
        assert!(matches!(value.validate(), Err(ConfigError::Rule)));
    }
}
