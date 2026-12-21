//! Optional base text prices. Only public provider IDs leave the API.
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::{Arc, Mutex},
    time::Duration,
};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use time::{OffsetDateTime, format_description::well_known::Rfc3339};
use tokio::{
    sync::OnceCell,
    time::{Instant, timeout_at},
};

use super::{ModelRates, RateCard, RateSource};
use crate::{compatible::CompatibleProfile, evaluation::EvaluationConfiguration};

const PROVIDERS: &[(&str, &str)] = &[
    ("https://api.deepseek.com", "deepseek"),
    ("https://api.deepseek.com/v1", "deepseek"),
    ("https://api.openai.com/v1", "openai"),
    ("https://api.anthropic.com/v1", "anthropic"),
    ("https://openrouter.ai/api/v1", "openrouter"),
];

struct Snapshot {
    retry_at: Instant,
    source: Option<Arc<RateSource>>,
}

// Keep the fallback on the shared entry so cancelling the first waiter
// cannot discard it while another request takes over the refresh.
#[derive(Default)]
struct Entry {
    previous: Option<Arc<RateSource>>,
    refresh: OnceCell<Snapshot>,
}

#[derive(Default)]
pub struct Pricing {
    cache: Mutex<BTreeMap<&'static str, Arc<Entry>>>,
    #[cfg(test)]
    pub origin: Option<String>,
}

impl Pricing {
    // At most four entries. Concurrent submissions share a single download.
    async fn source(&self, id: &'static str) -> Option<Arc<RateSource>> {
        let entry = {
            let mut cache = self.cache.lock().ok()?;
            let entry = cache.entry(id).or_default();
            if let Some(snapshot) = entry.refresh.get() {
                if snapshot.retry_at > Instant::now() {
                    return snapshot.source.clone();
                }
                *entry = Arc::new(Entry {
                    previous: snapshot.source.clone(),
                    ..Entry::default()
                });
            }
            entry.clone()
        };
        entry
            .refresh
            .get_or_init(async || {
                let origin = "https://models.dev";
                #[cfg(test)]
                let origin = self.origin.as_deref().unwrap_or(origin);
                let source = download(origin, id).await.map(Arc::new);
                let ttl = if source.is_some() { 7 * 86400 } else { 300 };
                Snapshot {
                    retry_at: Instant::now() + Duration::from_secs(ttl),
                    source: source.or_else(|| entry.previous.clone()),
                }
            })
            .await
            .source
            .clone()
    }

    pub async fn card(
        &self,
        configs: &[EvaluationConfiguration],
        profiles: &[CompatibleProfile],
    ) -> Value {
        let providers = BTreeMap::from_iter(PROVIDERS.iter().copied());
        let mut selected = BTreeSet::new();
        for config in configs {
            let provider = if config.provider == "chatgpt" {
                "chatgpt"
            } else {
                let profile = profiles
                    .iter()
                    .find(|p| config.provider.strip_prefix("compatible-") == Some(&p.id));
                let Some(&id) =
                    profile.and_then(|p| providers.get(p.base_url.trim_end_matches('/')))
                else {
                    continue;
                };
                id
            };
            selected.insert((provider, config.model.as_str()));
        }

        let bundled: RateCard = serde_json::from_str(include_str!(
            "../../../../apps/range-web/src/lib/pricing/rate-card.json"
        ))
        .expect("validated bundled prices");
        let mut sources = Vec::new();
        // Keep the entire pricing lookup bounded even for mixed-provider plans.
        let deadline = Instant::now() + Duration::from_secs(2);
        for (provider, model) in selected {
            let id = if provider == "chatgpt" {
                "openai"
            } else {
                provider
            };
            let live = timeout_at(deadline, self.source(id)).await.ok().flatten();
            let fallback = bundled.sources.iter().filter(|s| s.provider == provider);
            if let Some((source, rate)) =
                live.as_deref().into_iter().chain(fallback).find_map(|s| {
                    s.models
                        .iter()
                        .find(|row| row.model == model)
                        .map(|row| (s, row))
                })
            {
                sources.push(RateSource {
                    provider: provider.to_owned(),
                    tariff: source.tariff.clone(),
                    url: source.url.clone(),
                    retrieved_at: source.retrieved_at.clone(),
                    digest: source.digest.clone(),
                    models: vec![rate.clone()],
                });
            }
        }
        let revision = digest(json!(sources).to_string().as_bytes());
        json!({"revision":revision, "sources":sources, "providers":providers})
    }
}

fn digest(bytes: &[u8]) -> String {
    base16ct::lower::encode_string(&Sha256::digest(bytes))
}

async fn download(origin: &str, id: &str) -> Option<RateSource> {
    let url = format!("{origin}/experimental/v2.0/providers/{id}.json");
    let mut response = reqwest::Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_millis(1500))
        .build()
        .ok()?
        .get(&url)
        .send()
        .await
        .ok()?;
    if response.status() != reqwest::StatusCode::OK {
        return None;
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.ok()? {
        if bytes.len() + chunk.len() > 2 * 1024 * 1024 {
            return None;
        }
        bytes.extend_from_slice(&chunk);
    }
    let data: Value = serde_json::from_slice(&bytes).ok()?;
    if data["id"] != id {
        return None;
    }
    let models: Vec<_> = data["models"]
        .as_object()?
        .iter()
        .filter(|(model, data)| data["id"] == model.as_str())
        .filter_map(|(model, data)| base_rates(model, &data["cost"]["text"]))
        .collect();
    if models.is_empty() {
        return None;
    }
    Some(RateSource {
        provider: id.to_owned(),
        tariff: "base".to_owned(),
        url,
        digest: digest(&bytes),
        retrieved_at: OffsetDateTime::now_utc().format(&Rfc3339).ok()?,
        models,
    })
}

// Models.dev v2 quotes USD per million. Keep the existing calculator's decimal
// precision and reject unknown cache tariffs instead of quietly rounding them.
fn base_rates(model: &str, text: &Value) -> Option<ModelRates> {
    let rate = |value: &Value| {
        let number = value.as_f64()?;
        let decimal = number.to_string();
        (!number.is_sign_negative()
            && number < 1e9
            && decimal
                .split_once('.')
                .is_none_or(|(_, fraction)| fraction.len() <= 6))
        .then_some(decimal)
    };
    let input = rate(&text["input"]["price"])?;
    let output = rate(&text["output"]["price"])?;
    let cache = &text["input"]["cache"];
    let read = rate(&cache["read"])?;
    let write = match cache.get("write") {
        None => input.clone(),
        Some(w) => rate(w.get("5m").or_else(|| w.get("30m")).unwrap_or(w))?,
    };
    Some(ModelRates {
        model: model.to_owned(),
        input,
        output,
        cache_read: read,
        cache_write: Some(write),
    })
}
