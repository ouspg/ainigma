//! Host image preparation. OCI transport/storage belongs to Podman; the
//! SmolVM adapter only sees a rootfs directory and workload defaults.
mod podman;

pub(crate) use podman::{prepare, release};

use crate::{Result, WorkerError};

/// Resolved OCI process defaults, kept independent of SmolVM's API types.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImageLaunch {
    pub command: Vec<String>,
    pub env: Vec<(String, String)>,
    pub workdir: Option<String>,
    pub user: Option<String>,
}

pub(crate) fn validate_oci_reference(reference: &str) -> Result<()> {
    let invalid = || {
        WorkerError::InvalidSpec(
            "OCI image must be registry/repository@sha256:<64 lowercase hex digits>".into(),
        )
    };
    let (repository, digest) = reference.split_once("@sha256:").ok_or_else(invalid)?;
    if digest.len() != 64
        || !digest
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
    {
        return Err(invalid());
    }
    let (registry, path) = repository.split_once('/').ok_or_else(invalid)?;
    if !(registry.contains('.') || registry.contains(':') || registry == "localhost")
        || registry.starts_with('-')
        || path.is_empty()
        || repository.contains("..")
        || !repository
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-/:".contains(&c))
        || path.split('/').any(str::is_empty)
    {
        return Err(invalid());
    }
    // Podman validates the remaining distribution-reference grammar.
    Ok(())
}

/// Attach the committed digest to a registry reference, without trusting a
/// mutable tag or accepting an inconsistent embedded digest.
pub(crate) fn committed_oci_reference(reference: &str, digest: &str) -> Result<String> {
    let reference = reference.strip_prefix("docker://").unwrap_or(reference);
    let digest = digest.strip_prefix("sha256:").unwrap_or(digest);
    let pinned = if let Some((_, existing)) = reference.split_once('@') {
        if existing != format!("sha256:{digest}") {
            return Err(WorkerError::InvalidSpec(
                "OCI reference and committed digest disagree".into(),
            ));
        }
        reference.to_owned()
    } else {
        // Drop a tag, but not a registry port.
        let slash = reference.rfind('/').unwrap_or(0);
        let repository = match reference.rfind(':') {
            Some(colon) if colon > slash => &reference[..colon],
            _ => reference,
        };
        format!("{repository}@sha256:{digest}")
    };
    validate_oci_reference(&pinned)?;
    Ok(pinned)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn committed_digest_replaces_tags_but_preserves_registry_ports() {
        let digest = "a".repeat(64);
        assert_eq!(
            committed_oci_reference("docker://registry.example:5000/team/app:v2", &digest).unwrap(),
            format!("registry.example:5000/team/app@sha256:{digest}")
        );
        assert!(
            committed_oci_reference(
                &format!("registry.example/app@sha256:{}", "b".repeat(64)),
                &digest
            )
            .is_err()
        );
    }

    #[test]
    fn rejects_mutable_short_and_non_registry_inputs() {
        for reference in [
            "alpine",
            "registry.example/app:latest",
            "--help",
            "file:///image.tar",
            "oci:/tmp/image",
        ] {
            assert!(validate_oci_reference(reference).is_err());
        }
        for repository in [
            "-host.example/app",
            "host.example/../app",
            "host.example//app",
            "host.example/a b",
        ] {
            assert!(
                validate_oci_reference(&format!("{repository}@sha256:{}", "a".repeat(64))).is_err()
            );
        }
    }
}
