//! Chat Completions options controlled by the server. Only these fields can
//! be merged into a request. Routing, messages, tools, streaming and the number
//! of choices stay under server control.
use std::collections::BTreeMap;

use serde::{Deserialize, Deserializer, Serialize};
use utoipa::ToSchema;

use crate::{
    error::Error,
    model::{JsonObject, MAX_SAFE_INTEGER, present, present_enum},
};

#[derive(Clone, Default, PartialEq, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ConnectionSettings {
    #[schema(nullable = false, pattern = "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$")]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub org_id: Option<String>,
    #[schema(nullable = false, pattern = "^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$")]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub project_id: Option<String>,
}

impl ConnectionSettings {
    pub(super) fn is_empty(&self) -> bool {
        self.org_id.is_none() && self.project_id.is_none()
    }

    pub(super) fn valid(&self) -> bool {
        [&self.org_id, &self.project_id]
            .into_iter()
            .flatten()
            .all(|id| {
                (1..=128).contains(&id.len())
                    && id.as_bytes()[0].is_ascii_alphanumeric()
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
            })
    }
}

#[derive(Clone, PartialEq, Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
enum Verbosity {
    Low,
    Medium,
    High,
}

#[derive(Clone, PartialEq, Deserialize, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
enum ServiceTier {
    Auto,
    Default,
    Flex,
    Scale,
    Priority,
    Fast,
}

pub(super) fn connection<'de, D: Deserializer<'de>>(d: D) -> Result<ConnectionSettings, D::Error> {
    JsonObject::deserialize(d).map(|object| object.0)
}

#[derive(Clone, Default, PartialEq, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ModelDefaults {
    #[schema(nullable = false, pattern = "^[a-z0-9][a-z0-9_-]{0,31}$")]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    pub reasoning_effort: Option<String>,
    #[schema(nullable = false, minimum = 1, maximum = 131072)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    max_completion_tokens: Option<u32>,
    /// For legacy endpoints. Mutually exclusive with max_completion_tokens.
    #[schema(nullable = false, minimum = 1, maximum = 131072)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    max_tokens: Option<u32>,
    #[schema(nullable = false, minimum = 0, maximum = 2)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    temperature: Option<f64>,
    #[schema(nullable = false, minimum = 0, maximum = 1)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    top_p: Option<f64>,
    #[schema(nullable = false, minimum = -2, maximum = 2)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    frequency_penalty: Option<f64>,
    #[schema(nullable = false, minimum = -2, maximum = 2)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    presence_penalty: Option<f64>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    verbosity: Option<Verbosity>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present_enum",
        skip_serializing_if = "Option::is_none"
    )]
    service_tier: Option<ServiceTier>,
    #[schema(nullable = false, minimum = -9007199254740991_i64, maximum = 9007199254740991_i64)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    seed: Option<i64>,
    #[schema(nullable = false, min_items = 1, max_items = 4)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    stop: Option<Vec<String>>,
    /// Map of decimal token IDs to biases from -100 to 100.
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    logit_bias: Option<BTreeMap<String, f64>>,
    #[schema(nullable = false)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    logprobs: Option<bool>,
    /// Requires logprobs to be true.
    #[schema(nullable = false, minimum = 0, maximum = 20)]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    top_logprobs: Option<u8>,
    #[schema(nullable = false, pattern = "^[!-~]{1,64}$")]
    #[serde(
        default,
        deserialize_with = "present",
        skip_serializing_if = "Option::is_none"
    )]
    prompt_cache_key: Option<String>,
}

impl ModelDefaults {
    pub(super) fn valid(&self, efforts: &[String]) -> bool {
        self.reasoning_effort
            .as_ref()
            .is_none_or(|level| efforts.contains(level))
            && !(self.max_tokens.is_some() && self.max_completion_tokens.is_some())
            && self
                .max_tokens
                .or(self.max_completion_tokens)
                .is_none_or(|n| (1..=131072).contains(&n))
            && self.temperature.is_none_or(|n| (0.0..=2.0).contains(&n))
            && self.top_p.is_none_or(|n| (0.0..=1.0).contains(&n))
            && [self.frequency_penalty, self.presence_penalty]
                .into_iter()
                .flatten()
                .all(|n| (-2.0..=2.0).contains(&n))
            && self
                .seed
                .is_none_or(|n| n.unsigned_abs() <= MAX_SAFE_INTEGER)
            && self.stop.as_ref().is_none_or(|values| {
                (1..=4).contains(&values.len())
                    && values
                        .iter()
                        .all(|s| (1..=256).contains(&s.len()) && !s.contains('\0'))
            })
            && self.logit_bias.as_ref().is_none_or(|values| {
                (1..=128).contains(&values.len())
                    && values.iter().all(|(id, bias)| {
                        id.parse::<u32>().is_ok_and(|n| n.to_string() == *id)
                            && (-100.0..=100.0).contains(bias)
                    })
            })
            && self
                .top_logprobs
                .is_none_or(|n| n <= 20 && self.logprobs == Some(true))
            && self.prompt_cache_key.as_ref().is_none_or(|key| {
                (1..=64).contains(&key.len()) && key.bytes().all(|b| b.is_ascii_graphic())
            })
    }

    pub(super) fn request(&self, effort: Option<&str>) -> Self {
        let mut options = self.clone();
        if options.max_tokens.is_none() && options.max_completion_tokens.is_none() {
            options.max_completion_tokens = Some(2048);
        }
        if let Some(level) = effort {
            options.reasoning_effort = Some(level.to_owned());
        }
        options
    }
}

// Use the same normalized name for updates, deletions, Vault and the HTTP
// request. Reject duplicate spellings instead of picking a value by map order.
pub(super) fn headers<'de, D, V>(d: D) -> Result<BTreeMap<String, V>, D::Error>
where
    D: Deserializer<'de>,
    V: Deserialize<'de>,
{
    use serde::de::{Error as _, MapAccess, Visitor};

    struct Headers<V>(std::marker::PhantomData<V>);
    impl<'de, V: Deserialize<'de>> Visitor<'de> for Headers<V> {
        type Value = BTreeMap<String, V>;

        fn expecting(&self, out: &mut std::fmt::Formatter) -> std::fmt::Result {
            out.write_str("a map of custom HTTP headers")
        }

        fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
            let mut headers = BTreeMap::new();
            while let Some((name, value)) = map.next_entry::<String, V>()? {
                let name = name.to_ascii_lowercase();
                if !valid_header_name(&name) || headers.insert(name, value).is_some() {
                    return Err(A::Error::custom("invalid custom header name"));
                }
            }
            Ok(headers)
        }
    }
    d.deserialize_map(Headers(std::marker::PhantomData))
}

pub(super) fn valid_header_name(name: &str) -> bool {
    crate::catalog::token(name, 64, b"-")
        && !matches!(
            name,
            "authorization"
                | "openai-organization"
                | "openai-project"
                | "host"
                | "connection"
                | "keep-alive"
                | "transfer-encoding"
                | "te"
                | "trailer"
                | "upgrade"
                | "expect"
                | "http2-settings"
                | "cookie"
                | "set-cookie"
                | "forwarded"
                | "via"
                | "from"
                | "origin"
                | "referer"
                | "user-agent"
                | "accept"
                | "accept-encoding"
                | "range"
                | "max-forwards"
                | "x-real-ip"
                | "x-method-override"
                | "x-url-scheme"
                | "x-host"
                | "x-client-ip"
                | "true-client-ip"
                | "cf-connecting-ip"
                | "x-forwarded"
        )
        && ![
            "content-",
            "proxy-",
            "sec-",
            "x-forwarded-",
            "x-original-",
            "x-rewrite-",
            "x-http-method",
            "x-envoy-",
            "x-ainigma-",
            "x-range-",
        ]
        .iter()
        .any(|prefix| name.starts_with(prefix))
}

pub(super) fn validate_headers(headers: &BTreeMap<String, String>) -> Result<(), Error> {
    let mut total = 0;
    for (name, value) in headers {
        total += name.len() + value.len();
        if !valid_header_name(name)
            || !(1..=2048).contains(&value.len())
            || value.trim_ascii() != value
            || !value.bytes().all(|b| (b' '..=b'~').contains(&b))
            || total > 8192
        {
            return Err(Error::InvalidInput);
        }
    }
    if headers.len() > 16 {
        return Err(Error::InvalidInput);
    }
    Ok(())
}
