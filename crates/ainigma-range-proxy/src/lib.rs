//! Scoped proxy sidecar for range evaluation harnesses.
//!
//! One hudsucker process serves the exact assigned target, optional provider
//! and external allowlists, and denies everything else. Target requests are
//! always intercepted so the ingress ticket can be injected only there and
//! target gateway TLS can be pinned. Provider/external HTTPS interception is
//! opt-in per configured route.
//!
//! The private JSON Lines protocol separates scoring metadata from bounded,
//! filtered HTTP diagnostics. Provider and opaque TLS content is never captured.

pub mod ca;
mod capture;
pub mod config;
pub mod connector;
pub mod event;
pub mod handler;
pub mod routes;
#[path = "../../range-http-trace.rs"]
mod trace_policy;

fn duration_ms(duration: std::time::Duration) -> u64 {
    // Both sidecar events and the operator stream use JS-safe integer counts.
    duration.as_millis().min(9_007_199_254_740_991) as u64
}
