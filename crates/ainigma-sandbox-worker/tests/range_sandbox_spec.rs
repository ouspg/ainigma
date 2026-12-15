use ainigma_sandbox_worker::{
    ImageRef, IsolationProfile, LabId, PORT_RANGE_START, ResourceSpec, SandboxRuntime, SandboxSpec,
    ServiceSpec, WorkerError,
};
use ainigma_task_service::Readiness;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use uuid::Uuid;

fn range_spec() -> SandboxSpec {
    let deadline_epoch = (SystemTime::now() + Duration::from_secs(3600))
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    SandboxSpec {
        lab: LabId {
            instance: Uuid::from_u128(1),
            incarnation: Uuid::from_u128(2),
        },
        runtime: SandboxRuntime::Podman,
        isolation: IsolationProfile::RangeHttp { deadline_epoch },
        image: ImageRef::Local(format!("sha256:{}", "a".repeat(64))),
        resources: ResourceSpec::default(),
        service: Some(ServiceSpec {
            guest_port: 8080,
            host_port: Some(PORT_RANGE_START),
            readiness: Readiness::legacy_http(),
        }),
    }
}

#[test]
fn recorded_range_spec_keeps_the_incarnation_and_absolute_deadline() {
    let spec = range_spec();
    let mut record = serde_json::to_value(&spec).unwrap();
    let restored: SandboxSpec = serde_json::from_value(record.clone()).unwrap();
    restored.validate().unwrap();
    assert_eq!(restored, spec);

    record["lab"]["incarnation"] = serde_json::to_value(Uuid::from_u128(3)).unwrap();
    let replacement: SandboxSpec = serde_json::from_value(record.clone()).unwrap();
    assert_eq!(restored.instance_id(), replacement.instance_id());
    assert_ne!(restored.lab, replacement.lab);

    record["lab"].as_object_mut().unwrap().remove("incarnation");
    assert!(serde_json::from_value::<SandboxSpec>(record).is_err());
}

#[test]
fn range_sandbox_spec_refuses_expired_and_unrepresentable_deadlines() {
    let spec = range_spec();
    spec.validate().unwrap();
    for deadline_epoch in [1, u64::MAX] {
        let invalid = SandboxSpec {
            isolation: IsolationProfile::RangeHttp { deadline_epoch },
            ..spec.clone()
        };
        assert!(matches!(
            invalid.validate(),
            Err(WorkerError::InvalidSpec(detail)) if detail.contains("range deadline")
        ));
    }
}

#[test]
fn range_sandbox_spec_accepts_any_nonzero_guest_port_with_the_same_isolation() {
    let mut spec = range_spec();
    for (guest_port, readiness) in [
        (1, Readiness::Tcp {}),
        (22, Readiness::Ssh {}),
        (u16::MAX, Readiness::legacy_http()),
    ] {
        spec.service = Some(ServiceSpec {
            host_port: Some(PORT_RANGE_START),
            guest_port,
            readiness,
        });
        spec.validate().unwrap();
    }
}

#[test]
fn range_sandbox_spec_requires_a_local_pinned_image_and_one_valid_service() {
    let spec = range_spec();
    spec.validate().unwrap();
    let registry_image = ImageRef::Oci(format!("registry.example/app@sha256:{}", "a".repeat(64)));
    registry_image.validate().unwrap();
    for (invalid, detail) in [
        (
            SandboxSpec {
                image: registry_image,
                ..spec.clone()
            },
            "range sandbox profile",
        ),
        (
            SandboxSpec {
                image: ImageRef::Local(format!("sha256:{}", "A".repeat(64))),
                ..spec.clone()
            },
            "local Podman image",
        ),
        (
            SandboxSpec {
                resources: ResourceSpec {
                    network: true,
                    ..spec.resources
                },
                ..spec.clone()
            },
            "range sandbox profile",
        ),
        (
            SandboxSpec {
                service: None,
                ..spec.clone()
            },
            "range sandbox profile",
        ),
        (
            SandboxSpec {
                service: Some(ServiceSpec {
                    guest_port: 0,
                    host_port: Some(PORT_RANGE_START),
                    readiness: Readiness::Ssh {},
                }),
                ..spec
            },
            "guest_port",
        ),
    ] {
        assert!(
            matches!(
                invalid.validate(),
                Err(WorkerError::InvalidSpec(message)) if message.contains(detail)
            ),
            "expected {detail}"
        );
    }
}
