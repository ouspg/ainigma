# syntax=docker/dockerfile:1
# Image for the headless development stack. See README.md.

# Compose also uses this image to build with the mounted Nix toolchain.
FROM quay.io/podman/stable:v6.2.1 AS runtime
RUN dnf install --assumeyes --setopt=install_weak_deps=False git-core postgresql /usr/bin/setpriv \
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
