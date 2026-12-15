# syntax=docker/dockerfile:1
# Images of the headless development stack; see README.md.

# Compiles the Rust workers. The tag must match rust-toolchain.toml: rustup
# refuses a different toolchain instead of downloading it on every build.
# Debian's C library is older than the runtime image's, so its binaries run there.
FROM docker.io/library/rust:1.99.1-slim-bookworm AS builder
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

# Runs the workers and the one-shot Supabase registration.
FROM quay.io/podman/stable:v6.2.1 AS runtime
RUN dnf install --assumeyes --setopt=install_weak_deps=False postgresql /usr/bin/setpriv \
  && dnf clean all
# Peer UIDs checked on the Unix socket.
RUN groupadd --gid 622 ainigma-challenge \
  && useradd --uid 620 --gid ainigma-challenge --no-create-home --shell /sbin/nologin ainigma-ingress \
  && useradd --uid 621 --gid ainigma-challenge --no-create-home --shell /sbin/nologin ainigma-sandbox-worker
# The builder and worker share a private rootless image store.
COPY <<EOF /etc/ainigma/containers.conf
[engine]
remote = true
active_service = "dev"
[engine.service_destinations.dev]
uri = "unix:///run/ainigma-dev/podman.sock"
EOF
COPY --chmod=0755 runtime.sh /usr/local/bin/ainigma-dev
ENTRYPOINT ["/usr/local/bin/ainigma-dev"]
