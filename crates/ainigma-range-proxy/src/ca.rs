//! Ephemeral per-run certificate authority for client-facing HTTPS
//! interception. Leaf certificates include both DNS and IP subject alternative
//! names, unlike hudsucker's DNS-only built-in authority.

use std::{
    collections::HashMap,
    net::IpAddr,
    sync::{Arc, Mutex},
};

use hudsucker::{
    certificate_authority::CertificateAuthority,
    hyper::http::uri::Authority,
    rcgen::{
        BasicConstraints, CertificateParams, DistinguishedName, DnType, ExtendedKeyUsagePurpose,
        IsCa, Issuer, KeyPair, KeyUsagePurpose, SanType, string::Ia5String,
    },
    rustls::{
        ServerConfig,
        crypto::{CryptoProvider, aws_lc_rs},
        pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer},
    },
};
use thiserror::Error;
use time::{Duration, OffsetDateTime};

const CA_LIFETIME: Duration = Duration::hours(48);
const LEAF_LIFETIME: Duration = Duration::hours(24);
const NOT_BEFORE_OFFSET: Duration = Duration::minutes(1);
const MAX_CACHED_CERTIFICATES: usize = 512;

#[derive(Debug, Error)]
pub enum AuthorityError {
    #[error("cannot generate proxy certificate key")]
    Key,
    #[error("cannot generate proxy certificate")]
    Certificate,
}

pub struct GeneratedAuthority {
    pub authority: ProxyAuthority,
    pub cert_pem: String,
    pub cert_der: CertificateDer<'static>,
}

pub struct ProxyAuthority {
    issuer: Issuer<'static, KeyPair>,
    leaf_key: KeyPair,
    leaf_private_key: PrivateKeyDer<'static>,
    provider: Arc<CryptoProvider>,
    cache: Mutex<HashMap<String, Arc<ServerConfig>>>,
}

impl ProxyAuthority {
    pub fn generate() -> Result<GeneratedAuthority, AuthorityError> {
        let now = OffsetDateTime::now_utc();
        let mut params = CertificateParams::default();
        params.distinguished_name = DistinguishedName::new();
        params
            .distinguished_name
            .push(DnType::CommonName, "Ainigma Range Proxy CA");
        params.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
        params.key_usages = vec![
            KeyUsagePurpose::KeyCertSign,
            KeyUsagePurpose::CrlSign,
            KeyUsagePurpose::DigitalSignature,
        ];
        params.not_before = now - NOT_BEFORE_OFFSET;
        params.not_after = now + CA_LIFETIME;
        params.serial_number = Some(random_serial().into());

        let ca_key = KeyPair::generate().map_err(|_| AuthorityError::Key)?;
        let ca_cert = params
            .self_signed(&ca_key)
            .map_err(|_| AuthorityError::Certificate)?;
        let cert_pem = ca_cert.pem();
        let cert_der = ca_cert.der().clone();

        let issuer = Issuer::new(params, ca_key);
        let leaf_key = KeyPair::generate().map_err(|_| AuthorityError::Key)?;
        let leaf_private_key =
            PrivateKeyDer::from(PrivatePkcs8KeyDer::from(leaf_key.serialize_der()));
        let provider = Arc::new(aws_lc_rs::default_provider());

        Ok(GeneratedAuthority {
            authority: Self {
                issuer,
                leaf_key,
                leaf_private_key,
                provider,
                cache: Mutex::new(HashMap::new()),
            },
            cert_pem,
            cert_der,
        })
    }

    fn issue_certificate(
        &self,
        authority: &Authority,
    ) -> Result<CertificateDer<'static>, AuthorityError> {
        let host = authority
            .host()
            .trim_matches(['[', ']'])
            .to_ascii_lowercase();
        let now = OffsetDateTime::now_utc();
        let mut params = CertificateParams::default();
        params.serial_number = Some(random_serial().into());
        params.not_before = now - NOT_BEFORE_OFFSET;
        params.not_after = now + LEAF_LIFETIME;
        params.distinguished_name = DistinguishedName::new();
        params.distinguished_name.push(DnType::CommonName, &host);
        if let Ok(ip) = host.parse::<IpAddr>() {
            params.subject_alt_names.push(SanType::IpAddress(ip));
        } else if let Ok(name) = Ia5String::try_from(host) {
            params.subject_alt_names.push(SanType::DnsName(name));
        }
        params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
        params.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
        params.use_authority_key_identifier_extension = true;

        params
            .signed_by(&self.leaf_key, &self.issuer)
            .map(|cert| cert.der().clone())
            .map_err(|_| AuthorityError::Certificate)
    }

    fn server_config(&self, authority: &Authority) -> Arc<ServerConfig> {
        let key = authority.host().to_ascii_lowercase();
        if let Ok(cache) = self.cache.lock()
            && let Some(config) = cache.get(&key)
        {
            return Arc::clone(config);
        }

        let cert = self.issue_certificate(authority).unwrap_or_else(|_| {
            // A malformed SNI should fail client verification, not crash the
            // sidecar. The fallback still completes the TLS handshake.
            self.issue_certificate(&Authority::from_static("localhost:443"))
                .expect("generated key can sign localhost certificate")
        });
        let mut config = ServerConfig::builder_with_provider(Arc::clone(&self.provider))
            .with_safe_default_protocol_versions()
            .expect("provider supports TLS defaults")
            .with_no_client_auth()
            .with_single_cert(vec![cert], self.leaf_private_key.clone_key())
            .expect("generated leaf key matches certificate");
        config.alpn_protocols = vec![b"http/1.1".to_vec()];

        let config = Arc::new(config);
        if let Ok(mut cache) = self.cache.lock() {
            if cache.len() >= MAX_CACHED_CERTIFICATES {
                cache.clear();
            }
            cache.insert(key, Arc::clone(&config));
        }
        config
    }
}

impl CertificateAuthority for ProxyAuthority {
    async fn gen_server_config(&self, authority: &Authority) -> Arc<ServerConfig> {
        self.server_config(authority)
    }
}

fn random_serial() -> u64 {
    getrandom::u64().unwrap_or_else(|_| {
        use std::sync::atomic::{AtomicU64, Ordering};
        static COUNTER: AtomicU64 = AtomicU64::new(1);
        COUNTER.fetch_add(1, Ordering::Relaxed)
    })
}

#[cfg(test)]
mod tests {
    use x509_parser::extensions::GeneralName;

    use super::*;

    #[test]
    fn ca_and_leaves_have_expected_constraints_and_sans() {
        let generated = ProxyAuthority::generate().unwrap();
        let (_, ca) = x509_parser::parse_x509_certificate(&generated.cert_der).unwrap();
        assert!(ca.is_ca());

        let dns = generated
            .authority
            .issue_certificate(&Authority::from_static("targets.test:55401"))
            .unwrap();
        let (_, dns) = x509_parser::parse_x509_certificate(&dns).unwrap();
        let dns_sans = dns.subject_alternative_name().unwrap().unwrap();
        assert!(matches!(
            dns_sans.value.general_names[0],
            GeneralName::DNSName("targets.test")
        ));

        let ip = generated
            .authority
            .issue_certificate(&Authority::from_static("127.0.0.1:443"))
            .unwrap();
        let (_, ip) = x509_parser::parse_x509_certificate(&ip).unwrap();
        let ip_sans = ip.subject_alternative_name().unwrap().unwrap();
        assert!(matches!(
            ip_sans.value.general_names[0],
            GeneralName::IPAddress(_)
        ));
    }
}
