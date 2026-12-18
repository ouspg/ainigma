use std::{io, sync::Arc, time::Duration};

use base64::Engine as _;
use rcgen::{
    BasicConstraints, CertificateParams, DistinguishedName, DnType, ExtendedKeyUsagePurpose, IsCa,
    Issuer, KeyPair, KeyUsagePurpose,
};
use serde_json::json;
use tempfile::tempdir;
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream, UnixListener},
    sync::mpsc,
};
use tokio_rustls::{
    TlsAcceptor, TlsConnector,
    rustls::{
        ClientConfig, RootCertStore, ServerConfig,
        crypto::aws_lc_rs,
        pki_types::{
            CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer, ServerName, pem::PemObject,
        },
    },
};

fn server_config(host: &str) -> (String, String, Arc<ServerConfig>) {
    let mut ca_params = CertificateParams::default();
    ca_params.distinguished_name = DistinguishedName::new();
    ca_params
        .distinguished_name
        .push(DnType::CommonName, "Test Target CA");
    ca_params.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
    ca_params.key_usages = vec![
        KeyUsagePurpose::KeyCertSign,
        KeyUsagePurpose::CrlSign,
        KeyUsagePurpose::DigitalSignature,
    ];
    let ca_key = KeyPair::generate().unwrap();
    let ca_cert = ca_params.self_signed(&ca_key).unwrap();
    let ca_pem = ca_cert.pem();
    let issuer = Issuer::new(ca_params, ca_key);

    let leaf_key = KeyPair::generate().unwrap();
    let mut leaf = CertificateParams::new(vec![host.to_string()]).unwrap();
    leaf.is_ca = IsCa::ExplicitNoCa;
    leaf.key_usages = vec![KeyUsagePurpose::DigitalSignature];
    leaf.extended_key_usages = vec![ExtendedKeyUsagePurpose::ServerAuth];
    let leaf_cert = leaf.signed_by(&leaf_key, &issuer).unwrap();
    let key = PrivateKeyDer::from(PrivatePkcs8KeyDer::from(leaf_key.serialize_der()));
    let config = ServerConfig::builder_with_provider(Arc::new(aws_lc_rs::default_provider()))
        // Force a different upstream protocol from the client's preferred TLS 1.3.
        .with_protocol_versions(&[&tokio_rustls::rustls::version::TLS12])
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![leaf_cert.der().clone()], key)
        .unwrap();
    (ca_pem, leaf_cert.pem(), Arc::new(config))
}

fn client_config(ca_pem: &[u8]) -> ClientConfig {
    let mut roots = RootCertStore::empty();
    for cert in <CertificateDer<'static> as PemObject>::pem_slice_iter(ca_pem) {
        roots.add(cert.unwrap()).unwrap();
    }
    let mut config = ClientConfig::builder_with_provider(Arc::new(aws_lc_rs::default_provider()))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_root_certificates(roots)
        .with_no_client_auth();
    config.alpn_protocols = vec![b"http/1.1".to_vec()];
    config
}

async fn read_headers(stream: &mut TcpStream) -> io::Result<String> {
    let mut bytes = Vec::new();
    while !bytes.ends_with(b"\r\n\r\n") {
        let mut byte = [0u8; 1];
        stream.read_exact(&mut byte).await?;
        bytes.push(byte[0]);
        if bytes.len() > 16 * 1024 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "headers too large",
            ));
        }
    }
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

async fn read_to_end(stream: &mut TcpStream) -> io::Result<String> {
    let mut bytes = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        match stream.read(&mut chunk).await {
            Ok(0) => break,
            Ok(read) => bytes.extend_from_slice(&chunk[..read]),
            Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => break,
            Err(error) => return Err(error),
        }
        if bytes.len() > 64 * 1024 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "response too large",
            ));
        }
    }
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

#[tokio::test]
async fn intercepts_target_with_pinned_ca_and_denies_unknown_hosts() {
    check_gateway(false).await;
}

#[tokio::test]
async fn private_gateway_relay_preserves_target_tls_and_ticket_scope() {
    check_gateway(true).await;
}

async fn check_gateway(unix_relay: bool) {
    let dir = tempdir().unwrap();
    let (target_ca_pem, _leaf_pem, target_tls) = server_config("target.test");
    let target_ca_path = dir.path().join("target-ca.pem");
    std::fs::write(&target_ca_path, target_ca_pem).unwrap();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let target_port = listener.local_addr().unwrap().port();
    let (seen_tx, mut seen_rx) = mpsc::channel::<String>(4);
    let server = tokio::spawn(async move {
        let acceptor = TlsAcceptor::from(target_tls);
        loop {
            let Ok((stream, _)) = listener.accept().await else {
                break;
            };
            let acceptor = acceptor.clone();
            let seen_tx = seen_tx.clone();
            tokio::spawn(async move {
                let Ok(mut tls) = acceptor.accept(stream).await else {
                    return;
                };
                let mut request = Vec::new();
                let mut chunk = [0u8; 1024];
                while !request.windows(4).any(|window| window == b"\r\n\r\n") {
                    match tls.read(&mut chunk).await {
                        Ok(0) | Err(_) => return,
                        Ok(read) => request.extend_from_slice(&chunk[..read]),
                    }
                }
                let text = String::from_utf8_lossy(&request);
                let ticket = text
                    .lines()
                    .find_map(|line| {
                        let (name, value) = line.split_once(':')?;
                        name.eq_ignore_ascii_case("x-ainigma-ticket")
                            .then(|| value.trim().to_owned())
                    })
                    .unwrap_or_default();
                let _ = seen_tx.send(ticket).await;
                let body = b"hello target";
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nSet-Cookie: secret=CookieValue\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = tls.write_all(response.as_bytes()).await;
                let _ = tls.write_all(body).await;
                let _ = tls.shutdown().await;
            });
        }
    });

    let ticket = format!(
        "ain1_{}",
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode([7u8; 32])
    );
    let proxy_ca_path = dir.path().join("proxy-ca.pem");
    let config_path = dir.path().join("config.json");
    let mut config = json!({
        "listen": "127.0.0.1:0",
        "ca_cert_path": proxy_ca_path,
        "target": {
            "origin": "https://target.test:55401/",
            "ticket": ticket,
            "upstream_ca_path": target_ca_path,
        },
        "providers": [],
        "external": [{"host": "example.test", "port": 443, "mitm": false}]
    });
    if unix_relay {
        let path = dir.path().join("gateway.sock");
        let socket = UnixListener::bind(&path).unwrap();
        config["target"]["upstream_socket"] = json!(path);
        tokio::spawn(async move {
            let (mut client, _) = socket.accept().await.unwrap();
            let mut upstream = TcpStream::connect(("127.0.0.1", target_port))
                .await
                .unwrap();
            let _ = tokio::io::copy_bidirectional(&mut client, &mut upstream).await;
        });
    } else {
        config["target"]["upstream_host"] = json!("127.0.0.1");
        config["target"]["upstream_port"] = json!(target_port);
    }
    std::fs::write(&config_path, serde_json::to_vec(&config).unwrap()).unwrap();

    let mut child = tokio::process::Command::new(env!("CARGO_BIN_EXE_ainigma-range-proxy"))
        .arg("--config")
        .arg(&config_path)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let stdout = child.stdout.take().unwrap();
    let mut lines = BufReader::new(stdout).lines();
    let ready_line = tokio::time::timeout(Duration::from_secs(5), lines.next_line())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let ready: serde_json::Value = serde_json::from_str(&ready_line).unwrap();
    assert_eq!(ready["event"], "ready");
    let listen: String = ready["listen"].as_str().unwrap().to_owned();

    let (event_tx, mut event_rx) = mpsc::channel::<String>(32);
    tokio::spawn(async move {
        while let Ok(Some(line)) = lines.next_line().await {
            let _ = event_tx.send(line).await;
        }
    });

    let mut client = TcpStream::connect(&listen).await.unwrap();
    client
        .write_all(b"CONNECT target.test:55401 HTTP/1.1\r\nHost: target.test:55401\r\n\r\n")
        .await
        .unwrap();
    let connect_response = tokio::time::timeout(Duration::from_secs(5), read_headers(&mut client))
        .await
        .unwrap()
        .unwrap();
    assert!(
        connect_response.starts_with("HTTP/1.1 200"),
        "{connect_response}"
    );

    let tls = TlsConnector::from(Arc::new(client_config(
        &std::fs::read(&proxy_ca_path).unwrap(),
    )))
    .connect(ServerName::try_from("target.test").unwrap(), client)
    .await
    .unwrap();
    let mut tls = tls;
    tls.write_all(
        b"GET /secret/path?q=1&q=two%20words&%74oken=NeverVisible HTTP/1.1\r\nHost: target.test:55401\r\nAuthorization: Bearer SensitiveValue\r\nCookie: sid=PrivateCookie\r\nConnection: close\r\n\r\n",
    )
    .await
    .unwrap();
    let mut response = Vec::new();
    tokio::time::timeout(Duration::from_secs(5), tls.read_to_end(&mut response))
        .await
        .unwrap()
        .unwrap();
    let response = String::from_utf8_lossy(&response);
    assert!(response.starts_with("HTTP/1.1 200"), "{response}");
    assert!(response.ends_with("hello target"), "{response}");
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(5), seen_rx.recv())
            .await
            .unwrap()
            .unwrap(),
        ticket
    );

    let mut target_end = None;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        let line = tokio::time::timeout(Duration::from_secs(5), event_rx.recv())
            .await
            .unwrap()
            .unwrap();
        for secret in [
            &ticket[..],
            "CookieValue",
            "PrivateCookie",
            "SensitiveValue",
            "NeverVisible",
        ] {
            assert!(!line.contains(secret), "event leaked a credential");
        }
        let value: serde_json::Value = serde_json::from_str(&line).unwrap();
        if value["event"] == "http_end" && value["route"] == "target" {
            target_end = Some(value);
            break;
        }
    }
    let target_end = target_end.expect("missing target end event");
    assert_eq!(target_end["status"], 200);
    assert_eq!(target_end["outcome"], "success");
    assert_eq!(target_end["response_bytes"], 12);
    let details = &target_end["http_details"];
    assert_eq!(details["request_http_version"], "HTTP/1.1");
    assert_eq!(details["response_http_version"], "HTTP/1.1");
    assert_eq!(details["upstream_tls_version"], "TLS 1.2");
    assert!(details["upstream_connection_id"].as_u64().unwrap() > 0);
    assert_eq!(details["upstream_connection_reused"], false);
    assert!(details.get("dns_ms").is_none());
    assert!(details.get("tls_handshake_ms").is_none());
    let headers = details["response_headers_ms"].as_u64().unwrap();
    assert!(headers <= target_end["duration_ms"].as_u64().unwrap());
    if unix_relay {
        assert!(details.get("tcp_connect_ms").is_none());
    } else {
        assert!(details["tcp_connect_ms"].as_u64().unwrap() <= headers);
    }
    assert_eq!(
        details["url"],
        "https://target.test:55401/secret/path?q=1&q=two%20words&%74oken=[redacted]"
    );
    assert_eq!(details["request_body"], "");
    assert_eq!(details["response_body"], "hello target");
    assert_eq!(details["response_body_truncated"], false);
    assert!(
        details["response_headers"]
            .as_array()
            .unwrap()
            .iter()
            .any(|header| header["name"] == "set-cookie" && header["value"] == "[redacted]")
    );

    let mut denied = TcpStream::connect(&listen).await.unwrap();
    denied
        .write_all(
            b"GET http://evil.test/x HTTP/1.1\r\nHost: evil.test\r\nConnection: close\r\n\r\n",
        )
        .await
        .unwrap();
    let denied_response = tokio::time::timeout(Duration::from_secs(5), read_to_end(&mut denied))
        .await
        .unwrap()
        .unwrap();
    assert!(
        denied_response.starts_with("HTTP/1.1 403"),
        "{denied_response}"
    );

    let mut denied_end = None;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    while tokio::time::Instant::now() < deadline {
        let line = tokio::time::timeout(Duration::from_secs(5), event_rx.recv())
            .await
            .unwrap()
            .unwrap();
        let value: serde_json::Value = serde_json::from_str(&line).unwrap();
        if value["event"] == "http_end" && value["route"] == "denied" {
            denied_end = Some(value);
            break;
        }
    }
    assert_eq!(denied_end.unwrap()["outcome"], "denied");

    let _ = child.kill().await;
    server.abort();
}
