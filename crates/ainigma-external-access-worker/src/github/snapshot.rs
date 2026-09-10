use super::failed_response;
use crate::github::types::{AuditLogEntry, GithubPendingInvitation, Organization, User};
use crate::http::{decode_body, send};
use crate::platform::{
    AcceptedInvitation, OrganizationSnapshot, PendingInvitation, ProviderError, SemanticCode,
};
use reqwest::{Client, StatusCode, header};
use std::collections::{HashMap, HashSet};

/// The page size for GitHub list endpoints. GitHub returns 30 items by
/// default and accepts at most 100. The maximum value gives the fewest
/// requests for one listing.
/// See https://docs.github.com/en/rest/using-the-rest-api/using-pagination-in-the-rest-api?apiVersion=2026-03-10
const GITHUB_PER_PAGE: usize = 100;

/// The ETag and body of one provider page. A conditional request with the
/// stored ETag receives `304 Not Modified`. A 304 response does not consume
/// the provider rate limit.
pub(crate) struct ConditionalCache {
    entries: std::sync::Mutex<HashMap<String, CachedPage>>,
    max_entries: usize,
}

impl Default for ConditionalCache {
    fn default() -> Self {
        Self::new(super::GithubLimits::default().max_cache_pages)
    }
}

struct CachedPage {
    etag: String,
    body: serde_json::Value,
    next: Option<String>,
}

impl ConditionalCache {
    /// Build a cache that keeps at most `max_entries` pages.
    pub(crate) fn new(max_entries: usize) -> Self {
        Self {
            entries: std::sync::Mutex::new(HashMap::new()),
            max_entries,
        }
    }

    fn etag(&self, url: &str) -> Option<String> {
        self.lock().get(url).map(|page| page.etag.clone())
    }

    /// Return the cached page only when its validator is the one that the
    /// request sent. A replaced page fails the lookup. Thus a 304 response
    /// cannot supply a body with a different validator.
    fn cached(
        &self,
        url: &str,
        expected_etag: &str,
    ) -> Option<(serde_json::Value, Option<String>)> {
        self.lock()
            .get(url)
            .filter(|page| page.etag == expected_etag)
            .map(|page| (page.body.clone(), page.next.clone()))
    }

    /// Store one page with its validator. When the cache is full, clear it
    /// first. A cleared page is fetched again with a full response.
    fn store(&self, url: &str, etag: String, body: serde_json::Value, next: Option<String>) {
        let mut entries = self.lock();
        if entries.len() >= self.max_entries {
            entries.clear();
        }
        entries.insert(url.to_owned(), CachedPage { etag, body, next });
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, CachedPage>> {
        self.entries.lock().expect("page cache lock poisoned")
    }
}

/// Return the next page number for a full page. Return an error when the list
/// did not end before the configured page limit.
fn next_page(page: u32, max_list_pages: u32) -> Result<u32, ProviderError> {
    if page >= max_list_pages {
        return Err(ProviderError::Semantic(
            SemanticCode::PaginationLimitExceeded,
        ));
    }
    Ok(page + 1)
}

/// Read one JSON page with a conditional request. Return the value and the
/// `rel="next"` link, if the provider sends one. A `304 Not Modified` response
/// is accepted only with the exact validator that the request sent. Every
/// other mismatch is an invalid response, never a stale body.
async fn get_page<T: serde::de::DeserializeOwned>(
    github: &Client,
    cache: &ConditionalCache,
    operation: &'static str,
    url: &str,
) -> Result<(T, Option<String>), ProviderError> {
    let cached_etag = cache.etag(url);
    let mut request = github.get(url);
    if let Some(etag) = &cached_etag {
        request = request.header(header::IF_NONE_MATCH, etag);
    }
    let response = send(operation, request).await?;
    if response.status() == StatusCode::NOT_MODIFIED {
        let Some(etag) = cached_etag else {
            return Err(ProviderError::InvalidResponse { operation });
        };
        let Some((body, next)) = cache.cached(url, &etag) else {
            return Err(ProviderError::InvalidResponse { operation });
        };
        return decode_value(operation, body, next);
    }
    if response.status() == StatusCode::FORBIDDEN && sso_required(&response) {
        return Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired));
    }
    if !response.status().is_success() {
        return Err(failed_response(operation, &response));
    }
    let etag = response
        .headers()
        .get(header::ETAG)
        .and_then(|value| value.to_str().ok())
        .map(str::to_owned);
    let next = response
        .headers()
        .get(header::LINK)
        .and_then(|value| value.to_str().ok())
        .and_then(next_link);
    let body: serde_json::Value = decode_body(operation, response).await?;
    let (data, next) = decode_value(operation, body.clone(), next)?;
    if let Some(etag) = etag {
        cache.store(url, etag, body, next.clone());
    }
    Ok((data, next))
}

/// Decode one page value into the requested type.
fn decode_value<T: serde::de::DeserializeOwned>(
    operation: &'static str,
    body: serde_json::Value,
    next: Option<String>,
) -> Result<(T, Option<String>), ProviderError> {
    serde_json::from_value(body)
        .map(|data| (data, next))
        .map_err(|_| ProviderError::InvalidResponse { operation })
}

/// Look up the current login for a stable user ID. Verify that the response ID
/// matches the request.
pub(crate) async fn user_login_by_id(
    github: &Client,
    api_url: &str,
    github_user_id: &str,
) -> Result<String, ProviderError> {
    let response = send(
        "lookup_github_user",
        github.get(format!("{api_url}/user/{github_user_id}")),
    )
    .await?;
    if !response.status().is_success() {
        return Err(failed_response("lookup_github_user", &response));
    }
    let user = decode_body::<User>("lookup_github_user", response).await?;
    if user.id.to_string() != github_user_id {
        return Err(ProviderError::InvalidResponse {
            operation: "lookup_github_user",
        });
    }
    Ok(user.login)
}

/// Verify the stored stable user ID and group ID. Return the login only for an
/// active membership. A pending membership returns `None`.
pub(super) async fn active_member(
    github: &Client,
    api_url: &str,
    organization: &str,
    group_id: &str,
    user_id: &str,
) -> Result<Option<String>, ProviderError> {
    const OP: &str = "lookup_github_membership";
    // Resolve the stored ID, never a webhook-supplied or cached login.
    let login = user_login_by_id(github, api_url, user_id).await?;
    let response = send(
        OP,
        github.get(format!("{api_url}/orgs/{organization}/memberships/{login}")),
    )
    .await?;
    if response.status() == StatusCode::NOT_FOUND {
        return Ok(None);
    }
    if !response.status().is_success() {
        return Err(failed_response(OP, &response));
    }
    #[derive(serde::Deserialize)]
    struct Membership {
        state: String,
        user: User,
        organization: Organization,
    }
    let membership: Membership = decode_body(OP, response).await?;
    if membership.user.id.to_string() != user_id
        || membership.organization.id.to_string() != group_id
    {
        return Err(ProviderError::InvalidResponse { operation: OP });
    }
    match membership.state.as_str() {
        "active" => Ok(Some(membership.user.login)),
        "pending" => Ok(None),
        _ => Err(ProviderError::InvalidResponse { operation: OP }),
    }
}

/// Collect the member-group snapshot: the organization ID, active members,
/// pending invitations, and the audit-log entries that confirm invitation
/// acceptance.
pub(crate) async fn organization_snapshot(
    github: &Client,
    cache: &ConditionalCache,
    max_list_pages: u32,
    api_url: &str,
    organization: &str,
    unresolved_invitation_ids: &HashSet<&str>,
) -> Result<OrganizationSnapshot, ProviderError> {
    let organization_id = organization_id(github, api_url, organization).await?;
    let active_members =
        list_active_members(github, cache, max_list_pages, api_url, organization).await?;
    let pending_invitations = if unresolved_invitation_ids.is_empty() {
        Vec::new()
    } else {
        list_pending_invitations(github, cache, max_list_pages, api_url, organization).await?
    };
    let pending_invitation_ids: HashSet<&str> = pending_invitations
        .iter()
        .map(|invitation| invitation.id.as_str())
        .collect();
    let accepted_invitation_ids: HashSet<&str> = unresolved_invitation_ids
        .iter()
        .filter(|id| !pending_invitation_ids.contains(*id))
        .copied()
        .collect();
    let audit_log = if accepted_invitation_ids.is_empty() {
        Vec::new()
    } else {
        list_member_additions(
            github,
            cache,
            max_list_pages,
            api_url,
            organization,
            &accepted_invitation_ids,
        )
        .await?
    };

    Ok(OrganizationSnapshot {
        organization_id,
        active_members,
        pending_invitations: pending_invitations
            .into_iter()
            .map(|mut invitation| (std::mem::take(&mut invitation.id), invitation))
            .collect(),
        accepted_invitations: audit_log
            .into_iter()
            .filter(|entry| entry.action == "org.add_member")
            .filter_map(|mut entry| {
                Some((
                    entry.invitation_id.take()?.into_string(),
                    AcceptedInvitation {
                        user_id: entry.user_id.take()?.into_string(),
                    },
                ))
            })
            .collect(),
    })
}

/// Read the organization ID. Detect the SSO requirement.
async fn organization_id(
    github: &Client,
    api_url: &str,
    organization: &str,
) -> Result<String, ProviderError> {
    let response = send(
        "lookup_github_organization",
        github.get(format!("{api_url}/orgs/{organization}")),
    )
    .await?;
    if response.status() == StatusCode::FORBIDDEN && sso_required(&response) {
        return Err(ProviderError::Semantic(SemanticCode::SingleSignOnRequired));
    }
    if !response.status().is_success() {
        return Err(failed_response("lookup_github_organization", &response));
    }
    decode_body::<Organization>("lookup_github_organization", response)
        .await
        .map(|organization| organization.id.to_string())
}

/// List every active organization member, page by page. The page limit
/// applies to the listing.
async fn list_active_members(
    github: &Client,
    cache: &ConditionalCache,
    max_list_pages: u32,
    api_url: &str,
    organization: &str,
) -> Result<HashMap<String, String>, ProviderError> {
    let mut members_by_id = HashMap::new();
    let mut page = 1;

    loop {
        let url = format!(
            "{api_url}/orgs/{organization}/members?filter=all&per_page={GITHUB_PER_PAGE}&page={page}"
        );
        let (members, _) =
            get_page::<Vec<User>>(github, cache, "list_github_members", &url).await?;
        let member_count = members.len();
        members_by_id.extend(
            members
                .into_iter()
                .map(|member| (member.id.to_string(), member.login)),
        );
        if member_count < GITHUB_PER_PAGE {
            break;
        }
        page = next_page(page, max_list_pages)?;
    }

    Ok(members_by_id)
}

/// Find the audit-log entries for the given invitation IDs. The cursor link
/// controls the pages. The page limit applies to the scan.
async fn list_member_additions(
    github: &Client,
    cache: &ConditionalCache,
    max_list_pages: u32,
    api_url: &str,
    organization: &str,
    invitation_ids: &HashSet<&str>,
) -> Result<Vec<AuditLogEntry>, ProviderError> {
    let mut entries = Vec::new();
    let mut remaining_invitation_ids: HashSet<&str> = invitation_ids.iter().copied().collect();
    let mut next_url = Some(format!(
        "{api_url}/orgs/{organization}/audit-log?phrase=action%3Aorg.add_member&order=desc&per_page={GITHUB_PER_PAGE}"
    ));
    let mut page = 0;

    while let Some(url) = next_url.take() {
        page += 1;
        if page > max_list_pages {
            return Err(ProviderError::Semantic(
                SemanticCode::PaginationLimitExceeded,
            ));
        }
        let (page_entries, next) =
            get_page::<Vec<AuditLogEntry>>(github, cache, "list_github_audit_log", &url).await?;
        let entry_count = page_entries.len();
        for entry in page_entries {
            if entry
                .invitation_id
                .as_ref()
                .is_some_and(|id| remaining_invitation_ids.remove(id.as_cow().as_ref()))
            {
                entries.push(entry);
            }
        }
        if remaining_invitation_ids.is_empty() {
            break;
        }
        next_url = trusted_next_link(api_url, next);
        if entry_count == 0 {
            break;
        }
    }

    Ok(entries)
}

/// Extract the `rel="next"` URL from a Link header.
fn next_link(link_header: &str) -> Option<String> {
    link_header.split(',').find_map(|link| {
        let mut parts = link.split(';');
        let url = parts
            .next()?
            .trim()
            .trim_start_matches('<')
            .trim_end_matches('>');
        let relation = parts.next()?.trim();
        (relation == "rel=\"next\"").then(|| url.to_owned())
    })
}

/// Accept a pagination link only when it points into the configured API base.
/// A provider response cannot redirect the authenticated client to another
/// host.
fn trusted_next_link(api_url: &str, link: Option<String>) -> Option<String> {
    let prefix = format!("{api_url}/");
    link.filter(|url| url.starts_with(&prefix))
}

/// List every pending organization invitation, page by page. The page limit
/// applies to the listing.
pub(crate) async fn list_pending_invitations(
    github: &Client,
    cache: &ConditionalCache,
    max_list_pages: u32,
    api_url: &str,
    organization: &str,
) -> Result<Vec<PendingInvitation>, ProviderError> {
    let mut invitations = Vec::new();
    let mut page = 1;

    loop {
        let url = format!(
            "{api_url}/orgs/{organization}/invitations?per_page={GITHUB_PER_PAGE}&page={page}"
        );
        let (page_invitations, _) = get_page::<Vec<GithubPendingInvitation>>(
            github,
            cache,
            "list_github_invitations",
            &url,
        )
        .await?;
        let invitation_count = page_invitations.len();
        invitations.extend(
            page_invitations
                .into_iter()
                .map(GithubPendingInvitation::into_platform),
        );
        if invitation_count < GITHUB_PER_PAGE {
            break;
        }
        page = next_page(page, max_list_pages)?;
    }

    Ok(invitations)
}

/// Return `true` when the response says that the organization requires SSO.
fn sso_required(response: &reqwest::Response) -> bool {
    response
        .headers()
        .get("x-github-sso")
        .and_then(|value| value.to_str().ok())
        .is_some_and(|value| value.contains("required"))
}

#[cfg(test)]
mod tests {
    use super::{ConditionalCache, get_page, next_link, next_page, trusted_next_link};
    use crate::github::GithubLimits;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    #[test]
    fn extracts_next_audit_log_link() {
        assert_eq!(
            next_link(
                r#"<https://api.github.com/orgs/example/audit-log?after=abc>; rel="next", <https://api.github.com/orgs/example/audit-log?before=xyz>; rel="prev""#
            ),
            Some("https://api.github.com/orgs/example/audit-log?after=abc".to_owned())
        );
    }

    #[test]
    fn page_limit_continues_a_list_within_the_limit() {
        let limit = GithubLimits::default().max_list_pages;
        assert_eq!(next_page(1, limit).expect("page two"), 2);
        assert_eq!(
            next_page(limit - 1, limit).expect("the last allowed page"),
            limit
        );
    }

    #[test]
    fn page_limit_stops_an_endless_list() {
        let limit = GithubLimits::default().max_list_pages;
        let error = next_page(limit, limit).expect_err("the limit stops the list");
        assert_eq!(error.code(), "provider_pagination_limit_exceeded");
    }

    /// Serve one raw HTTP response per connection. The cache tests use a real
    /// loopback server so that the conditional request headers, the `304`
    /// status, and the body handling are exercised together. A mock crate
    /// would add a dependency without removing the loopback socket.
    fn serve(responses: Vec<String>) -> (String, std::sync::mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("test listener");
        let address = listener.local_addr().expect("test address");
        let (sender, receiver) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            for response in responses {
                let (stream, _) = listener.accept().expect("test connection");
                let mut reader = BufReader::new(stream.try_clone().expect("test stream"));
                let mut request = String::new();
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).expect("read request") == 0 || line == "\r\n" {
                        break;
                    }
                    request.push_str(&line);
                }
                sender.send(request).expect("test request");
                let mut stream = stream;
                stream
                    .write_all(response.as_bytes())
                    .expect("write response");
                stream.flush().expect("flush response");
            }
        });
        (format!("http://{address}"), receiver)
    }

    /// Build one JSON response with an optional ETag.
    fn json_response(status: &str, etag: Option<&str>, body: &str) -> String {
        let etag = etag.map_or(String::new(), |value| format!("etag: {value}\r\n"));
        format!(
            "HTTP/1.1 {status}\r\ncontent-type: application/json\r\n{etag}content-length: {}\r\nconnection: close\r\n\r\n{body}",
            body.len()
        )
    }

    /// Build the test client with a timeout. A protocol mismatch fails the
    /// test instead of blocking the test suite.
    fn test_client() -> reqwest::Client {
        reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(5))
            .build()
            .expect("test HTTP client")
    }

    #[tokio::test]
    async fn reuses_a_page_after_not_modified() {
        let page = r#"[{"id":1,"login":"first"}]"#;
        let (base, requests) = serve(vec![
            json_response("200 OK", Some("\"v1\""), page),
            json_response("304 Not Modified", Some("\"v1\""), ""),
        ]);
        let cache = ConditionalCache::default();
        let client = test_client();
        let url = format!("{base}/orgs/example/members");
        let (first, _) = get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &url)
            .await
            .expect("fresh page");
        let (second, _) = get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &url)
            .await
            .expect("cached page");
        assert_eq!(second, first);
        let first_request = requests.recv().expect("first request").to_ascii_lowercase();
        let second_request = requests
            .recv()
            .expect("second request")
            .to_ascii_lowercase();
        assert!(!first_request.contains("if-none-match"));
        assert!(second_request.contains("if-none-match: \"v1\""));
    }

    #[tokio::test]
    async fn rejects_not_modified_without_a_cached_page() {
        let (base, _requests) = serve(vec![json_response("304 Not Modified", None, "")]);
        let cache = ConditionalCache::default();
        let client = test_client();
        let url = format!("{base}/orgs/example/members");
        let error = get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &url)
            .await
            .expect_err("a 304 without a cached body is invalid");
        assert_eq!(error.code(), "list_test_response_invalid");
    }

    #[test]
    fn cache_overflow_drops_old_pages_without_mixing_them() {
        let max_entries = GithubLimits::default().max_cache_pages;
        let cache = ConditionalCache::default();
        cache.store(
            "https://example.invalid/one",
            "e1".to_owned(),
            serde_json::json!([1]),
            None,
        );
        for index in 0..max_entries {
            cache.store(
                &format!("https://example.invalid/{index}"),
                format!("e{index}"),
                serde_json::json!([index]),
                None,
            );
        }
        assert!(
            cache.cached("https://example.invalid/one", "e1").is_none(),
            "an overflowed page is dropped, not mixed"
        );
        for index in 0..max_entries {
            let url = format!("https://example.invalid/{index}");
            if let Some((body, _)) = cache.cached(&url, &format!("e{index}")) {
                assert_eq!(
                    body,
                    serde_json::json!([index]),
                    "a page keeps its own body"
                );
            }
        }
    }

    #[test]
    fn replaced_page_is_not_returned_for_a_late_not_modified() {
        let cache = ConditionalCache::default();
        let url = "https://example.invalid/page";
        cache.store(url, "v1".to_owned(), serde_json::json!([1]), None);
        cache.store(url, "v2".to_owned(), serde_json::json!([2]), None);
        assert!(
            cache.cached(url, "v1").is_none(),
            "a replaced validator fails the lookup"
        );
        assert_eq!(
            cache.cached(url, "v2"),
            Some((serde_json::json!([2]), None))
        );
    }

    /// Two threads replace and read one page at the same time. A returned body
    /// always belongs to the validator that was requested.
    #[test]
    fn concurrent_replacements_never_mix_validators_and_bodies() {
        use std::sync::Arc;
        let cache = Arc::new(ConditionalCache::default());
        let url = "https://example.invalid/page";
        let writer = {
            let cache = Arc::clone(&cache);
            std::thread::spawn(move || {
                for index in 0..5_000_u64 {
                    cache.store(url, format!("v{index}"), serde_json::json!([index]), None);
                }
            })
        };
        for _ in 0..20_000 {
            if let Some(etag) = cache.etag(url)
                && let Some((body, _)) = cache.cached(url, &etag)
            {
                let index: u64 = etag[1..].parse().expect("etag index");
                assert_eq!(body, serde_json::json!([index]));
            }
        }
        writer.join().expect("writer thread");
    }

    #[test]
    fn only_pagination_links_inside_the_api_base_are_followed() {
        assert_eq!(
            trusted_next_link(
                "https://api.github.com",
                Some("https://api.github.com/orgs/example/audit-log?after=abc".to_owned())
            ),
            Some("https://api.github.com/orgs/example/audit-log?after=abc".to_owned())
        );
        assert_eq!(
            trusted_next_link(
                "https://api.github.com",
                Some("https://attacker.invalid/collect".to_owned())
            ),
            None
        );
        assert_eq!(
            trusted_next_link(
                "https://api.github.com",
                Some("https://api.github.com.attacker.invalid/collect".to_owned())
            ),
            None
        );
    }

    #[tokio::test]
    async fn does_not_serve_one_url_from_another_url() {
        let (base, requests) = serve(vec![
            json_response("200 OK", Some("\"page-one\""), r#"[{"id":1}]"#),
            json_response("200 OK", Some("\"page-two\""), r#"[{"id":2}]"#),
            json_response("304 Not Modified", Some("\"page-one\""), ""),
        ]);
        let cache = ConditionalCache::default();
        let client = test_client();
        let first_url = format!("{base}/members?page=1");
        let second_url = format!("{base}/members?page=2");
        let (first, _) =
            get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &first_url)
                .await
                .expect("first page");
        let (second, _) =
            get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &second_url)
                .await
                .expect("second page");
        let (first_again, _) =
            get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &first_url)
                .await
                .expect("cached first page");
        assert_eq!(first, vec![serde_json::json!({"id": 1})]);
        assert_eq!(second, vec![serde_json::json!({"id": 2})]);
        assert_eq!(first_again, first);
        let _first_request = requests.recv().expect("request one");
        let second_request = requests.recv().expect("request two").to_ascii_lowercase();
        let third_request = requests.recv().expect("request three").to_ascii_lowercase();
        assert!(
            !second_request.contains("if-none-match"),
            "another URL does not receive a cached validator"
        );
        assert!(third_request.contains("if-none-match: \"page-one\""));
    }

    #[tokio::test]
    async fn a_changed_page_replaces_the_cached_body() {
        let (base, requests) = serve(vec![
            json_response("200 OK", Some("\"v1\""), "[1]"),
            json_response("200 OK", Some("\"v2\""), "[2]"),
            json_response("304 Not Modified", Some("\"v2\""), ""),
        ]);
        let cache = ConditionalCache::default();
        let client = test_client();
        let url = format!("{base}/members");
        let (first, _) = get_page::<Vec<u32>>(&client, &cache, "list_test", &url)
            .await
            .expect("first page");
        let (second, _) = get_page::<Vec<u32>>(&client, &cache, "list_test", &url)
            .await
            .expect("changed page");
        let (third, _) = get_page::<Vec<u32>>(&client, &cache, "list_test", &url)
            .await
            .expect("cached page");
        assert_eq!(first, vec![1]);
        assert_eq!(second, vec![2], "a newer provider body replaces the cache");
        assert_eq!(third, vec![2]);
        let _first_request = requests.recv().expect("request one");
        let second_request = requests.recv().expect("request two").to_ascii_lowercase();
        let third_request = requests.recv().expect("request three").to_ascii_lowercase();
        assert!(second_request.contains("if-none-match: \"v1\""));
        assert!(third_request.contains("if-none-match: \"v2\""));
    }

    #[tokio::test]
    async fn a_not_modified_response_never_uses_another_url() {
        let (base, _requests) = serve(vec![
            json_response("200 OK", Some("\"page-one\""), r#"[{"id":1}]"#),
            json_response("304 Not Modified", None, ""),
        ]);
        let cache = ConditionalCache::default();
        let client = test_client();
        let cached_url = format!("{base}/members?page=1");
        let other_url = format!("{base}/members?page=2");
        get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &cached_url)
            .await
            .expect("cached page");
        let error = get_page::<Vec<serde_json::Value>>(&client, &cache, "list_test", &other_url)
            .await
            .expect_err("a 304 for another URL has no cached body");
        assert_eq!(error.code(), "list_test_response_invalid");
    }
}
