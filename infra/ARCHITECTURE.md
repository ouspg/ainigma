# Ainigma staging infrastructure

This is the smallest deployment that keeps the public web surface, Supabase
state, and VM execution boundaries separate.

```text
Internet
  |
  |  80/443: staging.ainigma.ouspg.org
  |  31337: challenge.staging.ainigma.ouspg.org
  v
front VM
  Nginx: ACME, TLS 1.3, outer limits, HTTP Basic Auth for staging web only
  Astro: built into the NixOS image and run as a systemd service
  |
  +-- private HTTP --> data VM: Supabase API gateway (port 8000)
  |
  +-- private TCP --> worker-ingress VM: Rust ingress + sandbox worker
                                      |
                                      +-- loopback --> managed Smol microVMs

Optional later: task-builder service/VM publishes immutable, digest-pinned
workload artifacts for the worker. It does not provision VMs or accept traffic.
```

## Public names

- `staging.ainigma.ouspg.org` — Astro web application; protected by Nginx
  Basic Auth while staging.
- `api.staging.ainigma.ouspg.org` — Supabase API, Auth, Storage, and Realtime
  WebSocket traffic; authenticated by Supabase keys, sessions, and RLS, not
  the staging Basic Auth prompt. Normal HTTP requests are rejected rather
  than redirected, so the API never sends an HTTP redirect for a token-bearing
  request, returning a static JSON `403` response instead.
- `challenge.staging.ainigma.ouspg.org:31337` — participant TCP connections;
  Nginx applies the outer connection limits and the Rust ingress performs
  ticket admission, session limits, and worker routing.

Only the front VM is public. The data VM exposes Supabase API traffic only to
the front VM and keeps PostgreSQL/pooler ports private. The worker VM exposes
only its private ingress backend to the front VM and owns all microVM ports.

The browser uses the web hostname for the application and the API hostname
for Supabase. Nginx forwards the API's HTTP and Realtime WebSocket paths to
the data VM and forwards the challenge TCP stream to the worker-ingress VM.
TLS terminates at Nginx for the web/API names; the private worker hop is
authenticated separately. The challenge listener is currently TCP
pass-through: Nginx can cap connections, but application TLS/mTLS and ticket
admission still belong in the Rust ingress before this port is exposed to
untrusted users. Certificates are issued and renewed by NixOS ACME.

Pulumi owns OpenStack resources while DNS records are set manually; NixOS
owns each VM's immutable configuration and services. Pulumi provisions the
front, worker, and data/Supabase VMs, with the only floating IP attached to
the front host. The worker currently boots the shared base image and is not
yet sized for a large concurrent microVM fleet.
