//! The service a task exposes. Only the worker assigns its loopback endpoint.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::num::NonZeroU16;

/// A task may narrow the worker's CPU and RAM allocation. No other sandbox
/// configuration (notably networking or host paths) is accepted from a task.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(try_from = "BTreeMap<String, u32>")]
pub struct SandboxLimits {
    #[serde(skip_serializing_if = "Option::is_none")]
    cpus: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    memory_mib: Option<u32>,
}

impl TryFrom<BTreeMap<String, u32>> for SandboxLimits {
    type Error = &'static str;

    fn try_from(mut limits: BTreeMap<String, u32>) -> Result<Self, Self::Error> {
        let cpus = limits.remove("cpus");
        let memory_mib = limits.remove("memory_mib");
        if !limits.is_empty()
            || (cpus.is_none() && memory_mib.is_none())
            || cpus.is_some_and(|n| !(1..=16).contains(&n))
            || memory_mib.is_some_and(|n| !(64..=65_536).contains(&n))
        {
            return Err("invalid instance sandbox limits");
        }
        Ok(Self {
            cpus: cpus.map(|n| n as u8),
            memory_mib,
        })
    }
}

impl SandboxLimits {
    pub fn constrain(self, cpus: u8, memory_mib: u32) -> (u8, u32) {
        (
            cpus.min(self.cpus.unwrap_or(cpus)),
            memory_mib.min(self.memory_mib.unwrap_or(memory_mib)),
        )
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct TaskService {
    pub port: NonZeroU16,
    #[serde(default)]
    pub readiness: Readiness,
}

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(tag = "type", rename_all = "lowercase", deny_unknown_fields)]
pub enum Readiness {
    Tcp {},
    Ssh {},
    Http {
        path: HttpPath,
        #[serde(default)]
        status: HttpStatus,
    },
}

impl Default for Readiness {
    fn default() -> Self {
        Self::Tcp {}
    }
}

impl Readiness {
    /// Compatibility with range releases and sandbox labels predating service declarations.
    pub fn legacy_http() -> Self {
        Self::Http {
            path: HttpPath("/ready".into()),
            status: HttpStatus::default(),
        }
    }
}

/// A bounded, unambiguous path on the assigned service. The author cannot set
/// an authority, query, fragment, credentials or extra request headers.
#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(try_from = "String")]
pub struct HttpPath(String);

impl HttpPath {
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for HttpPath {
    type Error = &'static str;

    fn try_from(path: String) -> Result<Self, Self::Error> {
        let segments = path
            .strip_prefix('/')
            .ok_or("expected an absolute HTTP path")?;
        if path.len() > 256
            || segments.split_terminator('/').any(|part| {
                matches!(part, "" | "." | "..")
                    || !part.bytes().all(|b| {
                        b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~')
                    })
            })
        {
            return Err("invalid HTTP readiness path");
        }
        Ok(Self(path))
    }
}

/// Only a successful HTTP response may signal readiness.
#[derive(Clone, Copy, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(try_from = "u16")]
pub struct HttpStatus(u16);

impl HttpStatus {
    pub fn get(self) -> u16 {
        self.0
    }
}

impl Default for HttpStatus {
    fn default() -> Self {
        Self(200)
    }
}

impl TryFrom<u16> for HttpStatus {
    type Error = &'static str;

    fn try_from(status: u16) -> Result<Self, Self::Error> {
        match status {
            200..=299 => Ok(Self(status)),
            _ => Err("expected a 2xx HTTP readiness status"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{from_value, json, to_value};

    #[test]
    fn published_services_have_explicit_defaults() {
        for (declared, expected) in [
            (json!({"port": 22}), json!({"type": "tcp"})),
            (
                json!({"port": 22, "readiness":{"type":"ssh"}}),
                json!({"type":"ssh"}),
            ),
            (
                json!({"port": 80, "readiness":{"type":"http","path":"/"}}),
                json!({"type":"http","path":"/","status":200}),
            ),
        ] {
            let service: TaskService = from_value(declared.clone()).unwrap();
            assert_eq!(
                to_value(service).unwrap(),
                json!({"port":declared["port"],"readiness":expected})
            );
        }
    }

    #[test]
    fn rejects_unknown_fields_and_invalid_settings() {
        for invalid in [
            json!({"port":0}),
            json!({"port":65536}),
            json!({"port":80,"host":"anywhere"}),
            json!({"port":80,"readiness":{"type":"http"}}),
            json!({"port":80,"readiness":{"type":"tcp","path":"/"}}),
            json!({"port":80,"readiness":{"type":"ssh","user":"root"}}),
            json!({"port":80,"readiness":{"type":"other"}}),
            json!({"port":80,"readiness":{"type":"http","path":"/","status":302}}),
        ] {
            assert!(
                from_value::<TaskService>(invalid.clone()).is_err(),
                "{invalid}"
            );
        }
    }

    #[test]
    fn accepts_only_local_paths_with_unambiguous_segments() {
        for path in [
            "/",
            "/foo/",
            "/.well-known/ready_1~2",
            &format!("/{}", "a".repeat(255)),
        ] {
            assert_eq!(HttpPath::try_from(path.to_owned()).unwrap().as_str(), path);
        }
        for path in [
            "",
            "ready",
            "https://example.test",
            "//",
            "//host",
            "/foo//",
            "/./",
            "/../x",
            "/x/..",
            "/a?b",
            "/a#b",
            "/%20",
            "/x\r\nX: y",
            &format!("/{}", "a".repeat(256)),
        ] {
            assert!(HttpPath::try_from(path.to_owned()).is_err(), "{path:?}");
        }
    }
}
