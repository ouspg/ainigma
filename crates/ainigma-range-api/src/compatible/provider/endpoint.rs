use std::{
    io,
    net::{IpAddr, SocketAddr},
};

use reqwest::{
    Client, Url,
    dns::{Addrs, Name, Resolve, Resolving},
};

use crate::{error::Error, evaluation::EXECUTION};

pub(super) fn client(base: &str, allow_dev_endpoints: bool) -> Result<Client, Error> {
    if !valid_base(base, allow_dev_endpoints) {
        return Err(Error::InvalidProviderUrl);
    }
    Client::builder()
        .connect_timeout(EXECUTION.provider_connect_seconds.seconds())
        .timeout(EXECUTION.compatible_request_seconds.seconds())
        .redirect(reqwest::redirect::Policy::none())
        .retry(reqwest::retry::never())
        .no_proxy()
        .dns_resolver(PublicDns)
        .build()
        .map_err(|_| Error::Unavailable)
}

fn valid_base(base: &str, allow_dev_endpoints: bool) -> bool {
    if base.len() > 512 {
        return false;
    }
    let Ok(url) = Url::parse(base) else {
        return false;
    };
    let Some(host) = url.host_str() else {
        return false;
    };
    // Hyper connects to IP literals directly. Trust only the exact development
    // model endpoint, never its other paths, ports or DNS aliases.
    let allowed = match host {
        _ if allow_dev_endpoints && base == "http://10.0.2.2:8081/v1" => true,
        "127.0.0.1" | "[::1]" => {
            allow_dev_endpoints && matches!(url.scheme(), "http" | "https") && url.port().is_some()
        }
        _ if url.scheme() != "https" => false,
        _ if url.domain().is_some() => valid_dns_name(host),
        _ => host.trim_matches(['[', ']']).parse().is_ok_and(public_ip),
    };
    // Require canonical spelling and exclude credentials, query, fragments,
    // implicit normalization, and alternate spellings of loopback addresses.
    let path = if url.path() == "/" { "" } else { url.path() };
    allowed
        && url.port() != Some(0)
        && path.split('/').skip(1).all(|part| {
            !part.is_empty()
                && part
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
        })
        && base == format!("{}{path}", url.origin().ascii_serialization())
}

fn valid_dns_name(host: &str) -> bool {
    host.len() <= 253
        && host.contains('.')
        && !host.ends_with(".localhost")
        && !host.ends_with(".local")
        && host.split('.').all(|label| {
            (1..=63).contains(&label.len())
                && !label.starts_with('-')
                && !label.ends_with('-')
                && label
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

// Exclude the IANA IPv4 and IPv6 special-purpose registries, including
// translation and transition ranges, plus the Azure platform virtual address.
fn public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            !ip.is_private()
                && !ip.is_loopback()
                && !ip.is_link_local()
                && !ip.is_documentation()
                && !matches!(
                    ip.octets(),
                    [0 | 224..=255, ..]
                        | [100, 64..=127, ..]
                        | [168, 63, 129, 16]
                        | [192, 0, 0, _]
                        | [192, 31, 196, _]
                        | [192, 52, 193, _]
                        | [192, 88, 99, _]
                        | [192, 175, 48, _]
                        | [198, 18..=19, ..]
                )
        }
        IpAddr::V6(ip) => {
            // Only 2000::/3 is assignable global unicast. This also excludes
            // every IPv4-mapped address, even one containing a public IPv4.
            matches!(ip.segments(), [0x2000..=0x3fff, ..])
                && !matches!(
                    ip.segments(),
                    [0x2001, 0..=0x1ff | 0xdb8, ..]
                        | [0x2002, ..]
                        | [0x2620, 0x4f, 0x8000, ..]
                        | [0x3fff, 0..=0xfff, ..]
                )
        }
    }
}

struct PublicDns;

impl Resolve for PublicDns {
    fn resolve(&self, name: Name) -> Resolving {
        Box::pin(async move {
            // Resolve an absolute name to avoid local search domains. Hand
            // these exact addresses to Hyper, preserving the URL for TLS/SNI.
            let host = format!("{}.", name.as_str());
            let addresses = tokio::net::lookup_host((host.as_str(), 0)).await?;
            Ok(checked_addresses(addresses)?)
        })
    }
}

fn checked_addresses(addresses: impl Iterator<Item = SocketAddr>) -> io::Result<Addrs> {
    let mut checked = Vec::new();
    for address in addresses {
        if checked.len() == 64 || !public_ip(address.ip()) {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        checked.push(address);
    }
    if checked.is_empty() {
        return Err(io::ErrorKind::NotFound.into());
    }
    Ok(Box::new(checked.into_iter()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_canonical_public_https_or_explicit_local_development_bases() {
        for base in [
            "https://provider.example",
            "https://provider.example:8843/api/v1",
            "https://1.1.1.1/v1",
            "https://[2606:4700:4700::1111]/v1",
        ] {
            assert!(valid_base(base, false), "{base}");
        }
        for base in [
            "http://127.0.0.1:8080/v1",
            "https://127.0.0.1:8443/v1",
            "http://[::1]:8080/v1",
            "https://[::1]:8443/v1",
        ] {
            assert!(!valid_base(base, false), "{base}");
            assert!(valid_base(base, true), "{base}");
        }
        for base in [
            "http://provider.example/v1",
            "http://127.0.0.1/v1",
            "https://127.0.0.1/v1",
            "http://127.1:8080/v1",
            "http://[::1]:0/v1",
            "https://127.0.0.2:8080/v1",
            "https://localhost:8080/v1",
            "https://name.localhost:8080/v1",
            "https://name.local/v1",
            "https://intranet/v1",
            "https://bad..example/v1",
            "https://provider.example./v1",
            "https://provider.example/v1?key=x",
            "https://user@provider.example/v1",
            "https://provider.example/v1/",
            "https://provider.example/%2f",
            "https://provider.example/a/../b",
            "https://provider.example/v1#foo",
        ] {
            assert!(!valid_base(base, true), "{base}");
        }
        assert!(!valid_base(
            &format!("https://example.org/{}", "a".repeat(493)),
            false
        ));
    }

    #[test]
    fn local_development_allows_only_the_exact_model_gateway_base() {
        let base = "http://10.0.2.2:8081/v1";
        assert!(valid_base(base, true));
        assert!(!valid_base(base, false));

        for base in [
            "http://10.0.2.2/v1",
            "http://10.0.2.2:8080/v1",
            "http://10.0.2.3:8081/v1",
            "http://10.0.2.2:8081",
            "http://10.0.2.2:8081/v2",
            "http://10.0.2.2:8081/v1/",
            "http://10.0.2.2:08081/v1",
            "http://10.0.514:8081/v1",
            "https://10.0.2.2:8081/v1",
        ] {
            assert!(!valid_base(base, true), "{base}");
        }
    }

    #[test]
    fn special_addresses_are_rejected_as_literals_and_in_mixed_dns_answers() {
        let public: SocketAddr = "1.1.1.1:0".parse().unwrap();
        let other: SocketAddr = "[2606:4700:4700::1111]:0".parse().unwrap();
        let answers = [public, other];
        assert_eq!(
            checked_addresses(answers.into_iter())
                .unwrap()
                .collect::<Vec<_>>(),
            answers
        );
        assert!(checked_addresses(std::iter::empty()).is_err());
        assert!(checked_addresses(std::iter::repeat_n(public, 65)).is_err());
        for ip in [
            "0.0.0.0",
            "0.0.0.1",
            "10.0.0.1",
            "10.0.2.2",
            "100.64.0.1",
            "100.127.255.255",
            "127.0.0.1",
            "168.63.129.16",
            "169.254.169.254",
            "172.16.0.1",
            "172.31.255.255",
            "192.0.0.170",
            "192.0.2.1",
            "192.31.196.1",
            "192.52.193.1",
            "192.88.99.1",
            "192.168.0.1",
            "192.175.48.1",
            "198.18.0.1",
            "198.19.255.255",
            "198.51.100.1",
            "203.0.113.1",
            "224.0.0.1",
            "240.0.0.1",
            "255.255.255.255",
            "::",
            "::1",
            "::ffff:7f00:1",
            "::ffff:101:101",
            "64:ff9b::a9fe:a9fe",
            "64:ff9b:1::1",
            "100::1",
            "2001::1",
            "2001:2::1",
            "2001:1ff::1",
            "2001:db8::1",
            "2002::1",
            "2620:4f:8000::1",
            "3fff:fff::1",
            "5f00::1",
            "fc00::1",
            "fd00:ec2::254",
            "fe80::1",
            "fec0::1",
            "ff02::1",
        ] {
            let address = SocketAddr::new(ip.parse().unwrap(), 0);
            assert!(
                checked_addresses([public, address].into_iter()).is_err(),
                "{ip}"
            );
            let host = if address.is_ipv6() {
                format!("[{ip}]")
            } else {
                ip.to_owned()
            };
            assert!(
                !valid_base(&format!("https://{host}:8443/v1"), false),
                "{ip}"
            );
        }
    }
}
