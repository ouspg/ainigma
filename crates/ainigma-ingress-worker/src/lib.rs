//! Challenge-ingress protocol parsing, database contracts, and bounded relay.
//!
//! PostgreSQL remains authoritative for identity, budgets, routing, and
//! leases. This crate deliberately keeps ticket material out of diagnostics
//! and keeps database work outside the payload-forwarding path.

pub mod config;
pub mod database;
pub mod handshake;
pub mod relay;
pub mod worker_protocol;

#[cfg(all(target_os = "linux", feature = "splice-prototype"))]
pub mod splice;
