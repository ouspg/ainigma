use std::collections::BTreeSet;

use serde::{Deserialize, de::IgnoredAny};
use serde_json::{Value, value::RawValue};

use super::{Diagnostics, Error, echoes_access, object, parse_error, valid_effort};
use crate::{
    compatible::Completion,
    model::JsonObject,
    tool_calling::{
        InferenceReasoningItem, InferenceToolCall, MAX_CONTENT_BYTES,
        MAX_ENCRYPTED_REASONING_BYTES, MAX_PLAN_FRAME_BYTES, MAX_PLAN_MESSAGE_CONTENT_ITEMS,
        MAX_PLAN_OUTPUT_ITEMS, MAX_REASONING_ITEMS, MAX_TOOL_ARGUMENT_BYTES, MAX_TOOL_CALL_BYTES,
        MAX_TOOL_CALLS, valid_encrypted_reasoning, valid_tool_call_id, valid_tool_name,
    },
};

#[derive(Deserialize)]
struct Event<'a> {
    #[serde(rename = "type", default, deserialize_with = "crate::model::present")]
    kind: Option<String>,
    error: Option<IgnoredAny>,
    detail: Option<IgnoredAny>,
    status: Option<String>,
    #[serde(borrow)]
    response: Option<&'a RawValue>,
}

#[derive(Deserialize)]
struct Reply {
    #[serde(rename = "type")]
    event: Option<IgnoredAny>,
    detail: Option<IgnoredAny>,
    model: String,
    status: String,
    error: Option<IgnoredAny>,
    incomplete_details: Option<IgnoredAny>,
    reasoning: Option<JsonObject<Reasoning>>,
    usage: Option<JsonObject<Usage>>,
    output: Vec<JsonObject<Output>>,
}

#[derive(Deserialize)]
struct Reasoning {
    effort: Option<String>,
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum Output {
    Reasoning {
        #[serde(default)]
        id: Option<String>,
        #[serde(default)]
        encrypted_content: Option<String>,
    },
    Message {
        role: String,
        status: String,
        content: Vec<JsonObject<Content>>,
    },
    FunctionCall {
        call_id: String,
        name: String,
        arguments: String,
        #[serde(default)]
        status: Option<String>,
    },
}

#[derive(Deserialize)]
struct Content {
    #[serde(rename = "type")]
    kind: String,
    #[serde(default)]
    text: Option<String>,
}

#[derive(Default, Deserialize)]
struct Usage {
    input_tokens: Option<u64>,
    output_tokens: Option<u64>,
    input_tokens_details: Option<JsonObject<InputDetails>>,
    output_tokens_details: Option<JsonObject<OutputDetails>>,
}

#[derive(Default, Deserialize)]
struct InputDetails {
    cached_tokens: Option<u64>,
    cache_write_tokens: Option<u64>,
}

#[derive(Deserialize)]
struct OutputDetails {
    reasoning_tokens: Option<u64>,
}

/// Keep only one bounded SSE record plus the terminal response. Do not expose
/// deltas, reasoning summaries or a result from a partially consumed stream.
pub(super) struct Stream<'a> {
    diagnostics: Diagnostics<'a>,
    json_body: bool,
    record: Vec<u8>,
    after_cr: bool,
    started: bool,
    count: usize,
    reply: Option<Reply>,
}

impl<'a> Stream<'a> {
    pub(super) fn new(diagnostics: Diagnostics<'a>) -> Self {
        Self {
            diagnostics,
            json_body: false,
            record: Vec::new(),
            after_cr: false,
            started: false,
            count: 0,
            reply: None,
        }
    }

    pub(super) fn feed(&mut self, chunk: &[u8]) -> Result<(), Error> {
        for &byte in chunk {
            // A complete JSON envelope is also possible when streaming was
            // requested. Keep the same record bound, including across chunks.
            if !self.started {
                const BOM: &[u8] = b"\xef\xbb\xbf";
                if !self.record.is_empty() || byte == BOM[0] {
                    self.record.push(byte);
                    if !BOM.starts_with(&self.record) {
                        return Err(Error::InferenceFailed);
                    }
                    if self.record == BOM {
                        self.record.clear();
                    }
                    continue;
                }
                if byte.is_ascii_whitespace() {
                    continue;
                }
                self.started = true;
                self.json_body = byte == b'{';
            }
            if self.json_body {
                if self.record.len() >= MAX_PLAN_FRAME_BYTES {
                    return Err(Error::InferenceFailed);
                }
                self.record.push(byte);
                continue;
            }
            // CR, LF and CRLF each end one line, including across chunks.
            if self.after_cr && byte == b'\n' {
                self.after_cr = false;
                continue;
            }
            self.after_cr = byte == b'\r';
            let byte = if self.after_cr { b'\n' } else { byte };
            if byte == b'\n' && (self.record.is_empty() || self.record.ends_with(b"\n")) {
                self.event().inspect_err(|_| {
                    tracing::warn!(
                        event_number = self.count,
                        record_bytes = self.record.len(),
                        "invalid provider event"
                    )
                })?;
                self.record.clear();
            } else if self.record.len() >= MAX_PLAN_FRAME_BYTES {
                return Err(Error::InferenceFailed);
            } else {
                self.record.push(byte);
            }
        }
        Ok(())
    }

    fn event(&mut self) -> Result<(), Error> {
        let record = str::from_utf8(&self.record).map_err(|_| Error::InferenceFailed)?;
        let mut name = "";
        let mut data = String::new();
        for line in record.lines() {
            let (field, value) = line.split_once(':').unwrap_or((line, ""));
            let value = value.strip_prefix(' ').unwrap_or(value);
            match field {
                "" | "id" => {}
                "retry" if !value.is_empty() && value.bytes().all(|b| b.is_ascii_digit()) => {}
                "event" => name = value,
                "data" => {
                    data.push_str(value);
                    data.push('\n');
                }
                _ => return Err(Error::InferenceFailed),
            }
        }
        if data.pop().is_none() {
            return Ok(());
        }
        self.count += 1;
        if self.count > 8192 {
            return Err(Error::InferenceFailed);
        }
        if self.reply.is_some() {
            return if name.is_empty() && data == "[DONE]" {
                Ok(())
            } else {
                Err(Error::InferenceFailed)
            };
        }
        self.reply = self.decode(&data, Some(name))?;
        Ok(())
    }

    // Parse the discriminator from the original bytes. Converting to Value
    // first would erase duplicate keys and conflicting error markers.
    fn decode(&self, raw: &str, sse_name: Option<&str>) -> Result<Option<Reply>, Error> {
        let event: Event = object(raw)?;
        let kind = event.kind.as_deref();
        if sse_name.is_some_and(|name| !name.is_empty() && Some(name) != kind) {
            return Err(Error::InferenceFailed);
        }
        if event.error.is_some()
            || event.detail.is_some()
            || matches!(
                kind,
                Some("error" | "response.failed" | "response.incomplete")
            )
            || matches!(event.status.as_deref(), Some("failed" | "incomplete"))
        {
            let value = serde_json::from_str(raw).map_err(parse_error)?;
            return Err(self.diagnostics.provider_error(&value));
        }
        match kind {
            Some("response.completed") if event.status.is_none() => {
                object(event.response.ok_or(Error::InferenceFailed)?.get()).map(Some)
            }
            None if sse_name.is_none() && event.response.is_none() => object(raw).map(Some),
            Some("response.completed") | None => Err(Error::InferenceFailed),
            Some(_) if sse_name.is_some() => Ok(None),
            _ => Err(Error::InferenceFailed),
        }
    }

    pub(super) fn finish(
        self,
        model: &str,
        effort: Option<&str>,
        structured: bool,
    ) -> Result<Completion, Error> {
        self.finish_with(model, effort, structured, None)
    }

    pub(super) fn finish_chat(
        self,
        model: &str,
        effort: Option<&str>,
        tools: &BTreeSet<&str>,
    ) -> Result<Completion, Error> {
        self.finish_with(model, effort, false, Some(tools))
    }

    fn finish_with(
        mut self,
        model: &str,
        effort: Option<&str>,
        structured: bool,
        tools: Option<&BTreeSet<&str>>,
    ) -> Result<Completion, Error> {
        let access = self.diagnostics.access;
        if self.json_body {
            let raw = str::from_utf8(&self.record).map_err(|_| Error::InferenceFailed)?;
            self.reply = self.decode(raw, None)?;
            self.record.clear();
        }
        let reply = self.reply.ok_or_else(|| {
            tracing::warn!(
                events = self.count,
                remaining_bytes = self.record.len(),
                "missing terminal response"
            );
            Error::InferenceFailed
        })?;
        let observed = reply.reasoning.and_then(|r| r.0.effort);
        if !self.record.is_empty()
            || reply.event.is_some()
            || reply.detail.is_some()
            || reply.status != "completed"
            || reply.error.is_some()
            || reply.incomplete_details.is_some()
            || reply.model != model
            || observed
                .as_deref()
                .is_some_and(|e| !valid_effort(e) || effort.is_some_and(|v| e != v))
            || reply.output.len() > MAX_PLAN_OUTPUT_ITEMS
        {
            tracing::warn!(
                trailing_bytes = self.record.len(),
                completed = reply.status == "completed",
                has_error = reply.error.is_some() || reply.detail.is_some(),
                incomplete = reply.incomplete_details.is_some(),
                model_matches = reply.model == model,
                effort_matches = effort.is_none() || effort == observed.as_deref(),
                items = reply.output.len(),
                "invalid terminal response"
            );
            return Err(Error::InferenceFailed);
        }
        let mut message = None;
        let mut raw_calls = Vec::new();
        let mut raw_reasoning = Vec::new();
        for JsonObject(output) in reply.output {
            match output {
                Output::Reasoning {
                    id,
                    encrypted_content,
                } => {
                    if let Some(id) = id.as_deref()
                        && echoes_access(id, access)
                    {
                        return Err(Error::InferenceFailed);
                    }
                    if let Some(encrypted) = encrypted_content {
                        if echoes_access(&encrypted, access) {
                            return Err(Error::InferenceFailed);
                        }
                        if tools.is_some() && !encrypted.is_empty() {
                            raw_reasoning.push((id, encrypted));
                        }
                    }
                }
                Output::Message {
                    role,
                    status,
                    content,
                } => {
                    if message.is_some()
                        || role != "assistant"
                        || status != "completed"
                        || content.is_empty()
                        || content.len() > MAX_PLAN_MESSAGE_CONTENT_ITEMS
                    {
                        return Err(Error::InferenceFailed);
                    }
                    let mut combined = String::new();
                    for JsonObject(block) in content {
                        if block.kind != "output_text" {
                            return Err(Error::InferenceFailed);
                        }
                        let Some(text) = block.text else {
                            return Err(Error::InferenceFailed);
                        };
                        combined.push_str(&text);
                        if combined.len() > 64 * 1024 {
                            return Err(Error::InferenceFailed);
                        }
                    }
                    message = Some(combined);
                }
                Output::FunctionCall {
                    call_id,
                    name,
                    arguments,
                    status,
                } => {
                    if tools.is_none() || status.is_some_and(|value| value != "completed") {
                        return Err(Error::InferenceFailed);
                    }
                    raw_calls.push((call_id, name, arguments));
                }
            }
        }
        let usage = reply.usage.map(|u| u.0).unwrap_or_default();
        let input = usage.input_tokens_details.map(|d| d.0).unwrap_or_default();
        let counters = (
            usage.input_tokens,
            usage.output_tokens,
            input.cached_tokens,
            input.cache_write_tokens,
            usage
                .output_tokens_details
                .and_then(|d| d.0.reasoning_tokens),
        );
        let result = if let Some(tools) = tools {
            let text = message.unwrap_or_default();
            if text.len() > MAX_CONTENT_BYTES
                || echoes_access(&text, access)
                || raw_calls.len() > MAX_TOOL_CALLS
                || (text.is_empty() && raw_calls.is_empty())
                || (raw_calls.is_empty() && text.trim().is_empty())
            {
                return Err(Error::InferenceFailed);
            }
            let mut seen = BTreeSet::new();
            let mut calls = Vec::with_capacity(raw_calls.len());
            let mut total_raw = 0usize;
            let mut total_encoded = 0usize;
            for (call_id, name, arguments) in raw_calls {
                if !valid_tool_call_id(&call_id)
                    || !seen.insert(call_id.clone())
                    || echoes_access(&call_id, access)
                    || !valid_tool_name(&name)
                    || !tools.contains(name.as_str())
                    || echoes_access(&name, access)
                {
                    return Err(Error::InferenceFailed);
                }
                let raw = arguments.trim();
                let raw = if raw.is_empty() { "{}" } else { raw };
                if raw.len() > MAX_TOOL_ARGUMENT_BYTES || echoes_access(raw, access) {
                    return Err(Error::InferenceFailed);
                }
                let arguments: Value =
                    serde_json::from_str(raw).map_err(|_| Error::InferenceFailed)?;
                if !arguments.is_object() {
                    return Err(Error::InferenceFailed);
                }
                let encoded = serde_json::to_vec(&arguments).map_err(|_| Error::InferenceFailed)?;
                if encoded.len() > MAX_TOOL_ARGUMENT_BYTES {
                    return Err(Error::InferenceFailed);
                }
                total_raw += raw.len();
                total_encoded += encoded.len();
                if total_raw > MAX_TOOL_CALL_BYTES || total_encoded > MAX_TOOL_CALL_BYTES {
                    return Err(Error::InferenceFailed);
                }
                calls.push(InferenceToolCall {
                    id: call_id,
                    name,
                    arguments,
                });
            }
            let reasoning_items = if raw_reasoning.is_empty() {
                None
            } else {
                let mut collected = Vec::with_capacity(raw_reasoning.len());
                let mut total_encrypted = 0usize;
                let mut usable = raw_reasoning.len() <= MAX_REASONING_ITEMS;
                if usable {
                    for (id, encrypted_content) in raw_reasoning {
                        if id
                            .as_deref()
                            .is_some_and(|value| !valid_tool_call_id(value))
                            || !valid_encrypted_reasoning(&encrypted_content)
                        {
                            usable = false;
                            break;
                        }
                        total_encrypted += encrypted_content.len();
                        if total_encrypted > MAX_ENCRYPTED_REASONING_BYTES {
                            usable = false;
                            break;
                        }
                        collected.push(InferenceReasoningItem {
                            id,
                            encrypted_content,
                        });
                    }
                }
                if usable {
                    Some(collected)
                } else {
                    tracing::info!(
                        total_encrypted,
                        limit = MAX_ENCRYPTED_REASONING_BYTES,
                        "omitted oversized or malformed encrypted reasoning items from replay"
                    );
                    None
                }
            };
            let (
                input_tokens,
                output_tokens,
                cache_read_tokens,
                cache_write_tokens,
                reasoning_tokens,
            ) = counters;
            Completion {
                text,
                thinking: None,
                reasoning_items,
                input_tokens,
                output_tokens,
                cache_read_tokens,
                cache_write_tokens,
                reasoning_tokens,
                tool_calls: if calls.is_empty() { None } else { Some(calls) },
            }
        } else {
            if !raw_calls.is_empty() {
                return Err(Error::InferenceFailed);
            }
            let text = message.ok_or(Error::InferenceFailed)?;
            if text.is_empty() || text.len() > 64 * 1024 || echoes_access(&text, access) {
                return Err(Error::InferenceFailed);
            }
            if structured {
                // Preserve the original JSON for strict typed decoding by the
                // caller. Check escaped strings for credential echoes as well.
                if text.encode_utf16().count() > 4096 {
                    return Err(Error::InferenceFailed);
                }
                // The standalone provider can have an array or scalar schema.
                // Operator chat separately requires its exact ChatResult object.
                let decoded: Value = serde_json::from_str(&text).map_err(parse_error)?;
                if echoes_access(&decoded.to_string(), access)
                    || decoded
                        .get("text")
                        .and_then(Value::as_str)
                        .is_some_and(|s| echoes_access(s, access))
                {
                    return Err(Error::InferenceFailed);
                }
            }
            let (
                input_tokens,
                output_tokens,
                cache_read_tokens,
                cache_write_tokens,
                reasoning_tokens,
            ) = counters;
            Completion {
                text,
                thinking: None,
                reasoning_items: None,
                input_tokens,
                output_tokens,
                cache_read_tokens,
                cache_write_tokens,
                reasoning_tokens,
                tool_calls: None,
            }
        };
        if !result.valid_usage() {
            return Err(Error::InferenceFailed);
        }
        Ok(result)
    }
}
