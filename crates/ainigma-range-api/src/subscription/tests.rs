use axum::http::{StatusCode, header};
use reqwest::{Client, Url};
use serde_json::{Value, json};
use sqlx::postgres::PgPoolOptions;

use super::*;
use tokio::time::timeout;

fn fixture() -> Value {
    json!({
        "hostId": Uuid::new_v4().urn().to_string(),
        "clientId":"oaiapp_fixture","subject":"user",
        "credentials":{
            "clientId":"oaiapp_fixture","subject":"user",
            "accessToken":"access","refreshToken":"refresh","idToken":"one.two.three",
            "expiresAt":oauth::now_ms()+3_600_000,
            "scopes":["offline_access","resource.invoke","chatgpt.tokens.use.direct"]
        }
    })
}

fn profile(value: Value) -> Option<Profile> {
    parse_profile(&value.to_string())
}

#[test]
fn vault_registration_survives_disconnect_and_cannot_change_client_or_subject() {
    let saved = fixture();
    assert!(valid_profile(&saved.to_string()));
    assert!(!valid_profile(r#"{"hostId":"malformed"}"#));
    let mut record = profile(saved.clone()).unwrap();
    assert_eq!(serde_json::to_value(&record).unwrap(), saved);
    let credentials = record.credentials.take().unwrap();
    assert!(record.valid());
    assert_eq!(
        serde_json::to_value(&record).unwrap(),
        json!({
            "hostId":saved["hostId"],"clientId":"oaiapp_fixture","subject":"user"
        })
    );
    for (client, subject) in [("oaiapp_other", "user"), ("oaiapp_fixture", "another")] {
        assert!(
            record
                .register(client.into(), Grant::ConsentRequired(subject.into()))
                .is_err()
        );
    }
    assert!(matches!(
        record.register(
            "oaiapp_fixture".into(),
            Grant::ConsentRequired("user".into())
        ),
        Ok(Outcome::Disabled)
    ));
    assert_eq!(record.consent_required, Some(true));
    assert!(record.credentials.is_none());
    assert!(matches!(
        record.register("oaiapp_fixture".into(), Grant::Enabled(credentials)),
        Ok(Outcome::Welcome)
    ));
    assert_eq!(serde_json::to_value(&record).unwrap(), saved);
}

#[test]
fn invalid_vault_grants_fail_closed() {
    for (path, value) in [
        ("/hostId", json!("not-a-uuid")),
        ("/clientId", json!("app_other")),
        ("/clientId", Value::Null),
        ("/credentials/subject", json!("different")),
        ("/credentials/scopes", json!(["offline_access"])),
        ("/credentials/scopes", Value::Null),
        ("/credentials/accessToken", json!("a\nb")),
        ("/credentials/refreshToken", json!("")),
        ("/credentials/idToken", json!("broken")),
        ("/credentials/expiresAt", json!(0)),
    ] {
        let mut saved = fixture();
        *saved.pointer_mut(path).unwrap() = value;
        assert!(profile(saved).is_none(), "{path}");
    }
    let mut saved = fixture();
    saved["consentRequired"] = json!(true);
    assert!(profile(saved).is_none());
    let mut saved = fixture();
    saved["credentials"]["issuer"] = json!("https://example.test");
    assert!(profile(saved).is_none());
}

fn subscription() -> Subscription {
    let db = PgPoolOptions::new()
        .connect_lazy("postgres://localhost/unused")
        .unwrap();
    Subscription::new(
        db,
        Uuid::new_v4(),
        "https://range.example.test".to_owned(),
        None,
    )
    .unwrap()
}

#[test]
fn callback_requires_a_valid_browser_port_before_overriding_the_listener() {
    let parse = |browser: Option<&str>, listen: Option<&str>| {
        Callback::parse(browser.map(OsStr::new), listen.map(OsStr::new))
    };
    assert!(parse(None, None).unwrap().is_none());
    let local = parse(Some("55411"), None).unwrap().unwrap();
    assert_eq!(local.browser, local.listen);
    let remote = parse(Some("55411"), Some("882")).unwrap().unwrap();
    assert_eq!(remote.browser.get(), 55411);
    assert_eq!(remote.listen.get(), 882);
    assert!(parse(None, Some("882")).is_err());
    for bad in ["", "0", "65536", "127.0.0.1:882", "443 "] {
        assert!(parse(Some(bad), None).is_err());
        assert!(parse(Some("55411"), Some(bad)).is_err());
    }
}

#[cfg(not(target_os = "linux"))]
#[tokio::test]
async fn writers_fail_closed_without_abstract_sockets() {
    let mut service = subscription();
    Arc::get_mut(&mut service.core).unwrap().vault = Vault::Fixture(Some(fixture().to_string()));
    assert!(matches!(
        writer(Uuid::new_v4()).await,
        Err(Error::Unavailable)
    ));
    assert!(matches!(
        service.access().await,
        Err(AccessError::Unavailable)
    ));
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn shutdown_drains_the_owner_writer_and_does_not_block_another_owner() {
    let service = subscription();
    let owner = service.core.owner;
    let active = writer(owner).await.ok().unwrap();
    let mut drain = std::pin::pin!(service.drain());
    assert!(
        timeout(Duration::from_millis(20), &mut drain)
            .await
            .is_err()
    );
    assert!(writer(Uuid::new_v4()).await.is_ok());
    drop(active);
    assert!(
        timeout(Duration::from_secs(2), &mut drain)
            .await
            .unwrap()
            .is_ok()
    );
    assert!(writer(owner).await.is_ok());
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn current_access_checks_vault_each_time_without_rotating() {
    let mut service = subscription();
    let mut saved = fixture();
    for _ in 0..2 {
        Arc::get_mut(&mut service.core).unwrap().vault = Vault::Fixture(Some(saved.to_string()));
        assert_eq!(
            service.access().await.unwrap().token().expose_secret(),
            saved["credentials"]["accessToken"]
        );
        saved["credentials"]["accessToken"] = json!("replacement");
    }
    Arc::get_mut(&mut service.core).unwrap().vault = Vault::Fixture(None);
    assert!(matches!(
        service.access().await,
        Err(AccessError::SignInRequired)
    ));
    assert_eq!(service.generation(), 0);
}

#[tokio::test]
async fn browser_continuation_is_one_time_and_denial_uses_only_the_configured_origin() {
    browser_flow(false).await;
}

#[tokio::test]
async fn forwarded_browser_uses_its_own_loopback_authority_on_both_hops() {
    browser_flow(true).await;
}

async fn browser_flow(forwarded: bool) {
    let service = subscription();
    let mut tasks = JoinSet::new();
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let backend = listener.local_addr().unwrap();
    let mut tunnel = JoinSet::new();
    let browser_port = if forwarded {
        // Like an SSH local forward, relay bytes without rewriting Host.
        let proxy = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let port = proxy.local_addr().unwrap().port();
        tunnel.spawn(async move {
            loop {
                let (mut front, _) = proxy.accept().await.unwrap();
                let mut back = tokio::net::TcpStream::connect(backend).await.unwrap();
                tokio::io::copy_bidirectional(&mut front, &mut back)
                    .await
                    .unwrap();
            }
        });
        NonZeroU16::new(port)
    } else {
        None
    };
    // A denial exercises both HTTP hops without any provider or database call.
    let url = browser::start(
        &mut tasks,
        service.core.clone(),
        "synthetic".into(),
        0,
        &Profile::new(),
        listener,
        browser_port,
    )
    .ok()
    .unwrap();
    let expected = browser_port.map_or(backend.port(), NonZeroU16::get);
    assert!(url.starts_with(&format!("http://127.0.0.1:{expected}/connect/")));
    let client = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(3))
        .build()
        .unwrap();
    let wrong = client
        .get(&url)
        .header(
            header::HOST,
            if forwarded {
                backend.to_string()
            } else {
                "other.test".into()
            },
        )
        .send()
        .await
        .unwrap();
    assert_eq!(wrong.status(), StatusCode::NOT_FOUND);
    let first = client.get(&url).send().await.unwrap();
    assert_eq!(first.status(), StatusCode::SEE_OTHER);
    assert_eq!(first.headers()[header::REFERRER_POLICY], "no-referrer");
    assert_eq!(first.headers()[header::CACHE_CONTROL], "no-store");
    let cookie = first.headers()[header::SET_COOKIE].to_str().unwrap();
    assert!(cookie.contains("Path=/auth/callback; HttpOnly; SameSite=Lax"));
    let cookie = cookie.split(';').next().unwrap();
    let provider = Url::parse(first.headers()[header::LOCATION].to_str().unwrap()).unwrap();
    let value = |name| {
        provider
            .query_pairs()
            .find(|(key, _)| key == name)
            .unwrap()
            .1
            .into_owned()
    };
    let state = value("state");
    assert_eq!(
        value("redirect_uri"),
        format!("http://127.0.0.1:{expected}/auth/callback")
    );
    let callback = format!(
        "{}?state={state}&error=denied&error_description=private",
        value("redirect_uri")
    );
    assert_eq!(
        client.get(&url).send().await.unwrap().status(),
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        client.get(&callback).send().await.unwrap().status(),
        StatusCode::BAD_REQUEST
    );
    for (url, proof) in [
        (format!("{callback}&state={state}"), cookie.to_owned()),
        (callback.clone(), format!("{cookie}; {cookie}")),
        (callback.replace(&state, "wrong"), cookie.to_owned()),
    ] {
        let result = client
            .get(url)
            .header(header::COOKIE, proof)
            .send()
            .await
            .unwrap();
        assert_eq!(result.status(), StatusCode::BAD_REQUEST);
    }
    let response = client
        .get(callback)
        .header(header::COOKIE, cookie)
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert!(
        response.headers()[header::SET_COOKIE]
            .to_str()
            .unwrap()
            .ends_with("Max-Age=0")
    );
    let body = response.text().await.unwrap();
    assert!(body.contains("https://range.example.test/#catalog"));
    assert!(!body.contains("private") && !body.contains(&state) && !body.contains("synthetic"));
    timeout(Duration::from_secs(3), tasks.join_next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
}
