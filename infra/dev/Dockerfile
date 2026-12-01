# syntax=docker/dockerfile:1
# Images of the headless development stack; see README.md.

# Compiles the Rust workers. The tag must match rust-toolchain.toml: rustup
# refuses a different toolchain instead of downloading it on every build.
# Debian's C library is older than the runtime image's, so its binaries run there.
FROM docker.io/library/rust:1.98.1-slim-bookworm AS builder
RUN apt-get update \
  && apt-get install --yes --no-install-recommends mold \
  && rm -rf /var/lib/apt/lists/*
ENV CARGO_TARGET_DIR=/cargo/target/workspace \
  CARGO_PROFILE_DEV_DEBUG=line-tables-only \
  RUSTUP_AUTO_INSTALL=0 \
  RUSTFLAGS="-C link-arg=-fuse-ld=mold"
COPY --chmod=0755 build.sh /usr/local/bin/ainigma-dev-build
WORKDIR /src
ENTRYPOINT ["/usr/local/bin/ainigma-dev-build"]

# Runs the workers, and the one-shot registration with psql. Podman runs
# rootless as the sandbox worker's user, as on a NixOS worker host.
FROM quay.io/podman/stable:v5.7.1 AS runtime
RUN dnf install --assumeyes --setopt=install_weak_deps=False postgresql \
  && dnf clean all
# The peer UIDs ingress and the worker check on the shared socket. The worker
# maps each sandbox to intermediate IDs 200000-265535 (podman.rs), so its
# subordinate range must cover that many.
RUN groupadd --gid 622 ainigma-challenge \
  && useradd --uid 620 --gid ainigma-challenge --no-create-home --shell /sbin/nologin ainigma-ingress \
  && useradd --uid 621 --gid ainigma-challenge --no-create-home --shell /sbin/nologin ainigma-sandbox-worker \
  && echo "ainigma-sandbox-worker:1000000:265536" >> /etc/subuid \
  && echo "ainigma-sandbox-worker:1000000:265536" >> /etc/subgid
# Mirrors the NixOS worker module's engine settings.
COPY <<EOF /etc/ainigma/containers.conf
[engine]
cgroup_manager = "cgroupfs"
events_logger = "file"
runtime = "crun"
EOF
COPY --chmod=0755 runtime.sh /usr/local/bin/ainigma-dev
COPY register.sql /usr/local/share/ainigma-dev/register.sql
ENTRYPOINT ["/usr/local/bin/ainigma-dev"]
