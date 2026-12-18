//! Destination classification for the single sidecar. Target always wins over
//! provider and external allowlists; everything else is denied by default.

use serde::Serialize;

use crate::config::{Endpoint, RouteRule, ValidatedConfig};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RouteClass {
    Target,
    Provider,
    External,
    Denied,
}

impl RouteClass {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Target => "target",
            Self::Provider => "provider",
            Self::External => "external",
            Self::Denied => "denied",
        }
    }
}

#[derive(Debug, Clone)]
pub struct RouteMatch {
    pub class: RouteClass,
    pub host: String,
    pub port: u16,
    /// HTTPS requests for this route may be terminated and inspected.
    pub mitm: bool,
}

#[derive(Debug, Clone)]
pub struct Routes {
    target: Endpoint,
    providers: Vec<RouteRule>,
    external: Vec<RouteRule>,
}

impl Routes {
    pub fn from_config(config: &ValidatedConfig) -> Self {
        Self {
            target: config.target.clone(),
            providers: config.providers.clone(),
            external: config.external.clone(),
        }
    }

    /// Classify a CONNECT authority or an ordinary request. Plain HTTP is
    /// denied for the target origin; other routes must match an explicit rule.
    pub fn classify(&self, scheme: &str, host: &str, port: u16) -> Option<RouteMatch> {
        let scheme = scheme.to_ascii_lowercase();
        let host = host.trim_matches(['[', ']']).to_ascii_lowercase();
        if scheme == "https" && host == self.target.host && port == self.target.port {
            return Some(RouteMatch {
                class: RouteClass::Target,
                host,
                port,
                mitm: true,
            });
        }
        for (class, rules) in [
            (RouteClass::Provider, &self.providers),
            (RouteClass::External, &self.external),
        ] {
            for rule in rules.iter() {
                if rule.port == port && host_matches(&rule.host, &host) {
                    return Some(RouteMatch {
                        class,
                        host,
                        port,
                        mitm: rule.mitm,
                    });
                }
            }
        }
        None
    }
}

fn host_matches(pattern: &str, host: &str) -> bool {
    if let Some(suffix) = pattern.strip_prefix("*.") {
        host.len() > suffix.len() + 1
            && host.ends_with(suffix)
            && host.as_bytes()[host.len() - suffix.len() - 1] == b'.'
    } else {
        host == pattern
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{ProxyConfig, RouteRule, TargetConfig};

    fn routes() -> Routes {
        use base64::Engine as _;
        let config = ProxyConfig {
            listen: "127.0.0.1:0".parse().unwrap(),
            ca_cert_path: "/tmp/ca.pem".into(),
            target: TargetConfig {
                origin: "https://target.test:55401/".into(),
                ticket: format!(
                    "ain1_{}",
                    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode([9u8; 32])
                ),
                upstream_host: Some("127.0.0.1".into()),
                upstream_port: Some(55401),
                upstream_socket: None,
                upstream_ca_path: "/tmp/gateway.pem".into(),
            },
            providers: vec![RouteRule {
                host: "api.provider.test".into(),
                port: 443,
                mitm: true,
            }],
            external: vec![RouteRule {
                host: "*.allowed.test".into(),
                port: 443,
                mitm: false,
            }],
        }
        .validate()
        .unwrap();
        Routes::from_config(&config)
    }

    #[test]
    fn classifies_target_first_and_denies_by_default() {
        let routes = routes();
        let target = routes.classify("https", "TARGET.TEST", 55401).unwrap();
        assert_eq!(target.class, RouteClass::Target);
        assert!(target.mitm);
        assert!(routes.classify("http", "target.test", 55401).is_none());

        let provider = routes.classify("https", "api.provider.test", 443).unwrap();
        assert_eq!(provider.class, RouteClass::Provider);
        assert!(provider.mitm);

        let external = routes.classify("https", "sub.allowed.test", 443).unwrap();
        assert_eq!(external.class, RouteClass::External);
        assert!(!external.mitm);
        assert!(routes.classify("https", "allowed.test", 443).is_none());
        assert!(routes.classify("https", "evilallowed.test", 443).is_none());
        assert!(routes.classify("https", "unknown.test", 443).is_none());
    }
}
