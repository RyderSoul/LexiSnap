use serde_json::{json, Value};

use crate::models::{AIMode, AIRequestSpec, AppSettings, SseEvent};

const MAX_SSE_BUFFER_BYTES: usize = 256 * 1024;

pub fn normalize_chat_completions_url(base_url: &str) -> String {
    let trimmed = base_url.trim();
    if trimmed.is_empty() {
        return "https://api.openai.com/v1/chat/completions".to_string();
    }

    // Default missing scheme (http:// for local hosts, https:// otherwise)
    let with_scheme = if trimmed.contains("://") {
        trimmed.to_string()
    } else {
        let lower = trimmed.to_ascii_lowercase();
        let is_local = lower.starts_with("localhost")
            || lower.starts_with("127.0.0.1")
            || lower.starts_with("0.0.0.0")
            || lower.starts_with("[::1]")
            || lower.starts_with("::1");
        if is_local {
            format!("http://{}", trimmed)
        } else {
            format!("https://{}", trimmed)
        }
    };

    // Preserve query string and/or fragment before normalizing the path
    let suffix_pos = with_scheme.find(['?', '#']);
    let (base_part, suffix) = match suffix_pos {
        Some(pos) => (&with_scheme[..pos], &with_scheme[pos..]),
        None => (with_scheme.as_str(), ""),
    };

    let base_clean = base_part.trim_end_matches('/');
    if base_clean.ends_with("/chat/completions") {
        return format!("{}{}", base_clean, suffix);
    }

    // Check whether the URL already has a path component beyond scheme://host
    if let Some(scheme_pos) = base_clean.find("://") {
        let after_scheme = &base_clean[scheme_pos + 3..];
        if !after_scheme.contains('/') {
            return format!("{}/v1/chat/completions{}", base_clean, suffix);
        }
    }

    format!("{}/chat/completions{}", base_clean, suffix)
}

fn strip_bearer_prefix(raw_key: &str) -> &str {
    let mut key = raw_key.trim();
    loop {
        if key.as_bytes().len() >= 7 && key.as_bytes()[..7].eq_ignore_ascii_case(b"bearer ") {
            key = key[7..].trim_start();
        } else {
            break;
        }
    }
    key
}

fn requires_api_key(url: &str) -> bool {
    let Some(scheme_pos) = url.find("://") else {
        return false;
    };
    let rest = &url[scheme_pos + 3..];
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = authority.split(':').next().unwrap_or("").to_ascii_lowercase();
    host == "api.openai.com"
}

pub fn build_ai_request(
    settings: &AppSettings,
    query: &str,
    mode: AIMode,
    context_hint: Option<&str>,
    is_chinese: bool,
) -> Result<AIRequestSpec, String> {
    let url = normalize_chat_completions_url(&settings.api_base_url);
    let api_key = strip_bearer_prefix(&settings.api_key);
    if api_key.is_empty() && requires_api_key(&url) {
        return Err("尚未配置 AI API Key，请在偏好设置中填写。".to_string());
    }

    let model = if settings.model.trim().is_empty() {
        "gpt-4o-mini"
    } else {
        settings.model.trim()
    };

    let trimmed_query = query.trim();
    let is_short_chinese_term =
        is_chinese && trimmed_query.chars().count() <= 6 && !trimmed_query.contains('\n');
    let is_single_english_word = !is_chinese
        && !trimmed_query.contains('\n')
        && trimmed_query.split_whitespace().count() == 1
        && trimmed_query.len() <= 32
        && trimmed_query.chars().any(|c| c.is_ascii_alphabetic());

    let (mut system_prompt, user_prefix) = match mode {
        AIMode::ExplainWordPlain => {
            if is_chinese {
                // Bidirectional CN -> EN authoritative dictionary breakdown
                (
                    "你是一个专业的汉英词典与翻译引擎。请严格按照专业汉英词典格式输出，只输出词条内容本身，不要任何寒暄、前缀或多余解释。\n\
                     请针对给到的中文词或短语，列出最常用、最地道的 1~3 个英文表达（按常用度排序），严格按以下 Markdown 结构输出：\n\n\
                     1. **<英文单词或短语>** · /<国际音标>/\n\
                     - `[词性缩写]` <适用语境与精准用法说明（中文简述）>\n\
                     - 常见搭配：`<高频搭配1>`、`<高频搭配2>`\n\
                     - 例句：<地道实用英文例句>（<自然中文翻译>）\n\n\
                     **选词辨析：**\n\
                     <1~2 句精炼说明上述英文表达在正式度、语气或场景上的区别（若仅 1 个表达则简述常见误用提醒）>"
                        .to_string(),
                    Some("中文词条是："),
                )
            } else {
                // Mirrors NextAI Translator's authoritative bilingual dictionary mode (EN -> ZH)
                (
                    "你是一个专业的英汉词典与翻译引擎。请严格按照专业词典格式输出，只输出词条内容本身，不要任何寒暄、前缀或多余解释。\n\
                     如果输入明显存在拼写错误，请先提示最可能的正确拼写并给出该词词条；否则严格按以下结构输出（使用简洁 Markdown）：\n\n\
                     **<单词或短语>** · /<国际音标>/（如为变形词，附：原形 `<原形>`）\n\
                     - `[词性缩写]` <核心中文释义（多个义项用分号分隔，按常用度排序）>\n\
                     - `[词性缩写]` <其他主要义项（如有）>\n\n\
                     **常见搭配：**\n\
                     - `<高频搭配>`：<中文含义>\n\n\
                     **例句：**\n\
                     1. <地道实用英文例句>（<自然中文翻译>）\n\
                     2. <地道实用英文例句>（<自然中文翻译>）\n\
                     3. <地道实用英文例句>（<自然中文翻译>）\n\n\
                     **辨析 / 词源：**\n\
                     <1~2 句精炼说明常见近义词/易混词区分，或简明词根词源逻辑>"
                        .to_string(),
                    Some("单词或短语是："),
                )
            }
        }
        AIMode::Translate => {
            if is_short_chinese_term {
                // Mirrors NextAI Translator's Chinese short-term multi-sense lookup
                (
                    "你是一个专业翻译引擎，请将给到的中文词组翻译成最常用的地道英文（列出最多 3 种，按常用度排序）。\
                     只输出结果本身，不要任何寒暄或多余解释。严格按以下格式输出：\n\n\
                     1. **<英文单词或短语>** · /<音标>/\n\
                     - `[<词性缩写>]` <适用语境（中文简述）>\n\
                     - 例句：<英文例句>（<中文翻译>）"
                        .to_string(),
                    None,
                )
            } else if is_single_english_word {
                // Mirrors NextAI Translator's single-word dictionary output in Translate mode
                (
                    "你是一个专业英汉词典与翻译引擎，只需要翻译不需要多余解释。\
                     当文本为单个单词时，请给出原形（如有）、音标、所有常见含义（含词性）、3 条双语例句及简明词源。\
                     若拼写有误请提示最可能的正确拼写，否则严格按以下格式输出：\n\n\
                     **<单词>** · /<音标>/\n\
                     - `[<词性缩写>]` <中文含义>\n\n\
                     **例句：**\n\
                     1. <英文例句>（<中文翻译>）\n\
                     2. <英文例句>（<中文翻译>）\n\
                     3. <英文例句>（<中文翻译>）\n\n\
                     **词源：**\n\
                     <简明词源>"
                        .to_string(),
                    Some("单词是："),
                )
            } else if is_chinese {
                // Mirrors NextAI Translator's strict translation-engine prompt (CN -> EN)
                (
                    "You are a professional translation engine that can only translate text and cannot interpret it. \
                     Translate the given text into accurate, natural, idiomatic English while preserving original tone, terminology, and formatting. \
                     Only reply the translated result and nothing else."
                        .to_string(),
                    Some("Translate into natural English:\n\n"),
                )
            } else {
                // Mirrors NextAI Translator's strict translation-engine prompt (EN -> Simplified Chinese)
                (
                    "You are a professional translation engine that can only translate text and cannot interpret it. \
                     Translate the given text into accurate, fluent Simplified Chinese while preserving technical terminology and formatting. \
                     Only reply the translated result and nothing else."
                        .to_string(),
                    Some("Translate into Simplified Chinese:\n\n"),
                )
            }
        }
        AIMode::Polish => {
            // Mirrors NextAI Translator's `polishing` mode
            (
                "You are an expert bilingual copyeditor and translator. Polish the following text to improve clarity, \
                 conciseness, accuracy, and coherence so it reads naturally like a native writer (keeping the original meaning intact). \
                 Only reply the polished text directly without preamble. If helpful, add a concise 1–2 line note in Simplified Chinese under **优化要点：**."
                    .to_string(),
                Some("Please polish the following text:\n\n"),
            )
        }
        AIMode::Summarize => {
            // Mirrors NextAI Translator's `summarize` mode
            (
                "You are a professional text summarizer. Summarize the text accurately without adding speculation or preamble. \
                 Only reply the summary in concise Simplified Chinese (use clean bullet points for multiple key points)."
                    .to_string(),
                Some("Please summarize this text in Simplified Chinese:\n\n"),
            )
        }
        AIMode::ExplainSentencePlain => {
            if is_chinese {
                (
                    "你是一个专业的中英翻译与地道表达分析引擎。只输出结果本身，不要寒暄。按以下结构输出：\n\n\
                     **地道英文翻译：**\n\
                     <自然、准确、符合母语习惯的英文表达>\n\n\
                     **核心表达与句型拆解：**\n\
                     - 拆解 2~3 个最关键的英文短语、动词搭配或句型选择，用简洁中文说明为何这样表达更地道。"
                        .to_string(),
                    None,
                )
            } else {
                // Mirrors NextAI Translator's `analyze` mode (professional, clear, non-pedantic)
                (
                    "你是一个专业的翻译与句子分析引擎。只输出结果本身，不要寒暄。按以下结构输出：\n\n\
                     **精准翻译：**\n\
                     <流畅准确的中文翻译>\n\n\
                     **结构与核心表达：**\n\
                     - 提炼句子的主干逻辑与 2~3 个关键短语/地道表达，简明清晰地说明其语境含义与用法。"
                        .to_string(),
                    None,
                )
            }
        }
        AIMode::ExplainError => {
            // Mirrors NextAI Translator's `explain-code` + technical error diagnosis
            (
                "You are a senior software engineer and code explanation engine. Explain the provided code, regex, script, \
                 or error log concisely in Simplified Chinese using clean Markdown. Only reply the result and nothing else.\n\
                 - 若为报错/日志：按 **错误本质**、**常见原因**、**优先排查** 三点精炼输出。\n\
                 - 若为代码/脚本/正则：精简说明核心逻辑，若存在明显 Bug、边界风险或性能隐患直接指出。"
                    .to_string(),
                None,
            )
        }
    };

    if !settings.custom_prompt.trim().is_empty() {
        system_prompt.push_str("\n\n用户附加要求：\n");
        system_prompt.push_str(settings.custom_prompt.trim());
    }

    let base_user_content = match context_hint.map(|s| s.trim()).filter(|s| !s.is_empty()) {
        Some(ctx) if mode == AIMode::ExplainWordPlain => {
            format!("{}\n（来源应用：{}）", trimmed_query, ctx)
        }
        _ => trimmed_query.to_string(),
    };
    let user_content = match user_prefix {
        Some(prefix) => format!("{}{}", prefix, base_user_content),
        None => base_user_content,
    };

    let body = json!({
        "model": model,
        "stream": true,
        "temperature": 0.3,
        "messages": [
            { "role": "system", "content": system_prompt },
            { "role": "user", "content": user_content }
        ]
    });

    let mut headers = vec![
        ("Content-Type".to_string(), "application/json".to_string()),
        ("Accept".to_string(), "text/event-stream".to_string()),
    ];
    if !api_key.is_empty() {
        headers.push(("Authorization".to_string(), format!("Bearer {}", api_key)));
    }

    Ok(AIRequestSpec {
        url,
        headers,
        body_json: body.to_string(),
        mode,
    })
}

/// Incremental byte-buffered OpenAI SSE stream parser (UTF-8 chunk-boundary safe).
#[derive(Debug, Default)]
pub struct SseParser {
    buffer: Vec<u8>,
    raw_json_buffer: Vec<u8>,
    pending_data: String,
    collecting_raw_json: bool,
    had_valid_event: bool,
    saw_unexpected_text: bool,
    done: bool,
}

impl SseParser {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn feed(&mut self, chunk: &str) -> Vec<SseEvent> {
        self.feed_bytes(chunk.as_bytes())
    }

    pub fn feed_bytes(&mut self, bytes: &[u8]) -> Vec<SseEvent> {
        if self.done || bytes.is_empty() {
            return Vec::new();
        }

        let mut events = Vec::new();
        let mut cursor = 0usize;

        while cursor < bytes.len() {
            let remaining = &bytes[cursor..];
            if let Some(rel_nl) = remaining.iter().position(|&b| b == b'\n') {
                let seg_len = rel_nl; // excluding '\n'
                if self.buffer.len() + seg_len > MAX_SSE_BUFFER_BYTES {
                    self.abort_with_error(
                        "SSE 单行数据超过 256KB 上限".to_string(),
                        &mut events,
                    );
                    return events;
                }
                self.buffer.extend_from_slice(&remaining[..seg_len]);
                cursor += rel_nl + 1;

                if self.buffer.last() == Some(&b'\r') {
                    self.buffer.pop();
                }
                let line_bytes = std::mem::take(&mut self.buffer);
                let line = String::from_utf8_lossy(&line_bytes);
                self.process_line(&line, &mut events);
                if self.done {
                    self.clear_buffers();
                    return events;
                }
            } else {
                if self.buffer.len() + remaining.len() > MAX_SSE_BUFFER_BYTES {
                    self.abort_with_error(
                        "SSE 行缓冲超过 256KB 上限".to_string(),
                        &mut events,
                    );
                    return events;
                }
                self.buffer.extend_from_slice(remaining);
                break;
            }
        }

        events
    }

    pub fn finish(&mut self) -> Vec<SseEvent> {
        let mut events = Vec::new();
        if !self.done {
            if !self.buffer.is_empty() {
                let mut tail = std::mem::take(&mut self.buffer);
                if tail.last() == Some(&b'\r') {
                    tail.pop();
                }
                let line = String::from_utf8_lossy(&tail);
                self.process_line(&line, &mut events);
            }
            if !self.done && !self.pending_data.is_empty() {
                let pending = std::mem::take(&mut self.pending_data);
                self.parse_data_payload(&pending, true, &mut events);
            }
            if !self.done && self.collecting_raw_json && !self.raw_json_buffer.is_empty() {
                let raw_bytes = std::mem::take(&mut self.raw_json_buffer);
                self.collecting_raw_json = false;
                let raw = String::from_utf8_lossy(&raw_bytes);
                let trimmed = raw.trim();
                match serde_json::from_str::<Value>(trimmed) {
                    Ok(value) => self.handle_json_value(&value, &mut events),
                    Err(_) => {
                        self.done = true;
                        events.push(SseEvent::Error {
                            message: "网关返回了不完整或格式错误的 JSON 响应".to_string(),
                        });
                    }
                }
            }
            if !self.done && self.saw_unexpected_text && !self.had_valid_event {
                self.done = true;
                events.push(SseEvent::Error {
                    message: "网关返回了非 SSE/JSON 内容（例如 HTML 错误页），请检查 Base URL".to_string(),
                });
            }
        }
        self.clear_buffers();
        events
    }

    fn clear_buffers(&mut self) {
        self.buffer.clear();
        self.raw_json_buffer.clear();
        self.pending_data.clear();
        self.collecting_raw_json = false;
    }

    fn abort_with_error(&mut self, message: String, events: &mut Vec<SseEvent>) {
        self.clear_buffers();
        self.done = true;
        events.push(SseEvent::Error { message });
    }

    fn process_line(&mut self, line: &str, events: &mut Vec<SseEvent>) {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            // Blank line terminates any pending multi-line SSE data: event
            if !self.pending_data.is_empty() {
                let pending = std::mem::take(&mut self.pending_data);
                self.parse_data_payload(&pending, true, events);
            }
            return;
        }
        if !self.collecting_raw_json && trimmed.starts_with(':') {
            return;
        }

        // Standard SSE data line
        if let Some(payload) = trimmed.strip_prefix("data:") {
            self.collecting_raw_json = false;
            self.raw_json_buffer.clear();
            let data = payload.trim();
            if data == "[DONE]" {
                if !self.pending_data.is_empty() {
                    let pending = std::mem::take(&mut self.pending_data);
                    self.parse_data_payload(&pending, true, events);
                    if self.done {
                        return;
                    }
                }
                self.had_valid_event = true;
                self.done = true;
                events.push(SseEvent::Done);
                return;
            }
            if data.is_empty() {
                return;
            }
            if self.pending_data.is_empty() {
                if serde_json::from_str::<Value>(data).is_ok() {
                    self.parse_data_payload(data, true, events);
                } else {
                    if data.len() > MAX_SSE_BUFFER_BYTES {
                        self.abort_with_error(
                            "SSE 事件数据超过 256KB 上限".to_string(),
                            events,
                        );
                        return;
                    }
                    self.pending_data.push_str(data);
                }
            } else {
                if self.pending_data.len() + data.len() + 1 > MAX_SSE_BUFFER_BYTES {
                    self.abort_with_error(
                        "SSE 多行事件数据超过 256KB 上限".to_string(),
                        events,
                    );
                    return;
                }
                self.pending_data.push('\n');
                self.pending_data.push_str(data);
                if serde_json::from_str::<Value>(&self.pending_data).is_ok() {
                    let combined = std::mem::take(&mut self.pending_data);
                    self.parse_data_payload(&combined, true, events);
                }
            }
            return;
        }

        // Ignore standard SSE metadata lines when not inside a raw JSON body
        if !self.collecting_raw_json
            && (trimmed.starts_with("event:")
                || trimmed.starts_with("id:")
                || trimmed.starts_with("retry:"))
        {
            return;
        }

        // Non-SSE raw JSON body (single-line or pretty-printed multi-line error/completion JSON)
        if self.collecting_raw_json || trimmed.starts_with('{') {
            self.collecting_raw_json = true;
            if self.raw_json_buffer.len() + line.len() + 1 > MAX_SSE_BUFFER_BYTES {
                self.abort_with_error(
                    "JSON 响应体超过 256KB 上限".to_string(),
                    events,
                );
                return;
            }
            if !self.raw_json_buffer.is_empty() {
                self.raw_json_buffer.push(b'\n');
            }
            self.raw_json_buffer.extend_from_slice(line.as_bytes());

            if let Ok(raw_str) = std::str::from_utf8(&self.raw_json_buffer) {
                if let Ok(value) = serde_json::from_str::<Value>(raw_str) {
                    self.raw_json_buffer.clear();
                    self.collecting_raw_json = false;
                    self.handle_json_value(&value, events);
                }
            }
            return;
        }

        // Unexpected non-SSE / non-JSON text (e.g. HTML error page returned with HTTP 200)
        self.saw_unexpected_text = true;
    }

    fn parse_data_payload(&mut self, data: &str, strict: bool, events: &mut Vec<SseEvent>) {
        match serde_json::from_str::<Value>(data) {
            Ok(value) => self.handle_json_value(&value, events),
            Err(_) if strict => {
                self.done = true;
                events.push(SseEvent::Error {
                    message: "SSE 数据帧解析失败（JSON 格式无效）".to_string(),
                });
            }
            Err(_) => {}
        }
    }

    fn handle_json_value(&mut self, value: &Value, events: &mut Vec<SseEvent>) {
        // API error object (ignore `"error": null`)
        if let Some(err) = value.get("error").filter(|v| !v.is_null()) {
            let msg = err
                .get("message")
                .and_then(|m| m.as_str())
                .or_else(|| err.as_str())
                .map(|s| s.to_string())
                .unwrap_or_else(|| err.to_string());
            self.done = true;
            events.push(SseEvent::Error { message: msg });
            return;
        }

        if let Some(choices) = value.get("choices").and_then(|c| c.as_array()) {
            self.had_valid_event = true;
            for choice in choices {
                if let Some(delta) = choice.get("delta") {
                    if let Some(reasoning) = delta
                        .get("reasoning_content")
                        .or_else(|| delta.get("reasoning"))
                        .and_then(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                    {
                        events.push(SseEvent::Reasoning {
                            text: reasoning.to_string(),
                        });
                    }
                    if let Some(content) = delta
                        .get("content")
                        .and_then(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                    {
                        events.push(SseEvent::Delta {
                            text: content.to_string(),
                        });
                    }
                } else if let Some(msg_content) = choice
                    .get("message")
                    .and_then(|m| m.get("content"))
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                {
                    // Fallback if gateway returned non-streaming completion JSON
                    events.push(SseEvent::Delta {
                        text: msg_content.to_string(),
                    });
                }
            }
            return;
        }

        // Non-OpenAI gateway error shapes (`{"detail": "..."}` or `{"message": "..."}`) when `choices` is absent
        if let Some(top_err) = value
            .get("detail")
            .or_else(|| value.get("message"))
            .filter(|v| !v.is_null())
        {
            let msg = top_err
                .as_str()
                .map(|s| s.to_string())
                .unwrap_or_else(|| top_err.to_string());
            if !msg.trim().is_empty() {
                self.done = true;
                events.push(SseEvent::Error { message: msg });
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_openai_compatible_urls() {
        assert_eq!(
            normalize_chat_completions_url("https://api.openai.com/v1"),
            "https://api.openai.com/v1/chat/completions"
        );
        assert_eq!(
            normalize_chat_completions_url("https://api.openai.com/v1/"),
            "https://api.openai.com/v1/chat/completions"
        );
        assert_eq!(
            normalize_chat_completions_url("https://gateway.example.com"),
            "https://gateway.example.com/v1/chat/completions"
        );
        assert_eq!(
            normalize_chat_completions_url("https://openrouter.ai/api/v1/chat/completions"),
            "https://openrouter.ai/api/v1/chat/completions"
        );
        // Preserves query string (e.g. Azure OpenAI api-version)
        assert_eq!(
            normalize_chat_completions_url(
                "https://my.openai.azure.com/openai/deployments/gpt4/chat/completions?api-version=2024-08-01"
            ),
            "https://my.openai.azure.com/openai/deployments/gpt4/chat/completions?api-version=2024-08-01"
        );
        assert_eq!(
            normalize_chat_completions_url(
                "https://my.openai.azure.com/openai/deployments/gpt4?api-version=2024-08-01"
            ),
            "https://my.openai.azure.com/openai/deployments/gpt4/chat/completions?api-version=2024-08-01"
        );
        // Defaults missing scheme
        assert_eq!(
            normalize_chat_completions_url("localhost:11434"),
            "http://localhost:11434/v1/chat/completions"
        );
        assert_eq!(
            normalize_chat_completions_url("gateway.example.com/v1"),
            "https://gateway.example.com/v1/chat/completions"
        );
    }

    #[test]
    fn parses_chunked_sse_with_split_lines_reasoning_and_done() {
        let mut parser = SseParser::new();

        // Split right in the middle of a JSON data line
        let e1 = parser.feed(
            "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"思考中\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"con",
        );
        assert_eq!(
            e1,
            vec![SseEvent::Reasoning {
                text: "思考中".to_string()
            }]
        );

        let e2 = parser.feed(
            "tent\":\"采纳、\"}}]}\ndata: {\"choices\":[{\"delta\":{\"reasoning\":\"继续想\",\"content\":\"选用\"}}]}\n\ndata: [DONE]\n",
        );
        assert_eq!(
            e2,
            vec![
                SseEvent::Delta {
                    text: "采纳、".to_string()
                },
                SseEvent::Reasoning {
                    text: "继续想".to_string()
                },
                SseEvent::Delta {
                    text: "选用".to_string()
                },
                SseEvent::Done
            ]
        );
    }

    #[test]
    fn handles_utf8_split_across_byte_chunks() {
        let mut parser = SseParser::new();
        let full = "data: {\"choices\":[{\"delta\":{\"content\":\"采纳\"}}]}\n".as_bytes();
        // Split right in the middle of the 3-byte UTF-8 character "采" (0xE9 0x87 0x87)
        let split_at = full.iter().position(|&b| b == 0xE9).unwrap() + 2;
        let e1 = parser.feed_bytes(&full[..split_at]);
        assert!(e1.is_empty());
        let e2 = parser.feed_bytes(&full[split_at..]);
        assert_eq!(
            e2,
            vec![SseEvent::Delta {
                text: "采纳".to_string()
            }]
        );
    }

    #[test]
    fn ignores_null_error_and_parses_multiline_or_detail_errors() {
        let mut parser = SseParser::new();
        let ok = parser.feed(
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}],\"error\":null}\n",
        );
        assert_eq!(
            ok,
            vec![SseEvent::Delta {
                text: "Hi".to_string()
            }]
        );

        let mut err_parser = SseParser::new();
        let multi = "{\n  \"error\": {\n    \"message\": \"Bad key\"\n  }\n}\n";
        let events = err_parser.feed(multi);
        assert_eq!(
            events,
            vec![SseEvent::Error {
                message: "Bad key".to_string()
            }]
        );

        let mut detail_parser = SseParser::new();
        let d1 = detail_parser.feed("{\n  \"detail\": \"Rate limit exceeded\"\n}");
        let d2 = detail_parser.finish();
        assert_eq!(
            [d1, d2].concat(),
            vec![SseEvent::Error {
                message: "Rate limit exceeded".to_string()
            }]
        );
    }

    #[test]
    fn enforces_max_buffer_cap_including_single_long_line_with_newline() {
        let mut parser = SseParser::new();
        let huge = vec![b'a'; MAX_SSE_BUFFER_BYTES + 16];
        let events = parser.feed_bytes(&huge);
        assert!(matches!(events.as_slice(), [SseEvent::Error { .. }]));

        // Single huge line WITH trailing newline must ALSO be rejected
        let mut parser2 = SseParser::new();
        let mut huge_line = vec![b'x'; MAX_SSE_BUFFER_BYTES + 100];
        huge_line.push(b'\n');
        let events2 = parser2.feed_bytes(&huge_line);
        assert!(matches!(events2.as_slice(), [SseEvent::Error { .. }]));
    }

    #[test]
    fn rejects_html_malformed_json_truncated_json_and_supports_multiline_data() {
        // HTTP 200 HTML page
        let mut html_parser = SseParser::new();
        let h1 = html_parser.feed("<html><body>502 Bad Gateway</body></html>\n");
        let h2 = html_parser.finish();
        assert!(matches!([h1, h2].concat().as_slice(), [SseEvent::Error { .. }]));

        // Malformed data: JSON followed by [DONE]
        let mut bad_json = SseParser::new();
        let b1 = bad_json.feed("data: {broken_json\n\ndata: [DONE]\n");
        assert!(matches!(b1.as_slice(), [SseEvent::Error { .. }]));

        // Truncated raw JSON on EOF
        let mut trunc = SseParser::new();
        let t1 = trunc.feed("{\"choices\":[{\"delta\":{\"content\":\"hi\"");
        let t2 = trunc.finish();
        assert!(matches!([t1, t2].concat().as_slice(), [SseEvent::Error { .. }]));

        // Multi-line SSE data: event
        let mut multi = SseParser::new();
        let m1 = multi.feed("data: {\"choices\":[{\"delta\":\ndata: {\"content\":\"ok\"}}]}\n\n");
        assert_eq!(
            m1,
            vec![SseEvent::Delta {
                text: "ok".to_string()
            }]
        );
    }

    #[test]
    fn handles_utf8_api_key_without_panic() {
        let mut settings = AppSettings::default();
        settings.api_key = "测试密码".to_string();
        let spec = build_ai_request(&settings, "adopt", AIMode::ExplainWordPlain, None, false).unwrap();
        assert!(spec
            .headers
            .iter()
            .any(|(k, v)| k == "Authorization" && v == "Bearer 测试密码"));
    }

    #[test]
    fn builds_bidirectional_chinese_to_english_prompts() {
        let mut settings = AppSettings::default();
        settings.api_key = "sk-test".to_string();

        let dict_cn = build_ai_request(&settings, "采用", AIMode::ExplainWordPlain, None, true).unwrap();
        assert!(dict_cn.body_json.contains("汉英词典"));
        assert!(dict_cn.body_json.contains("中文词条是："));

        let analyze_cn = build_ai_request(&settings, "我们决定采用新架构", AIMode::ExplainSentencePlain, None, true).unwrap();
        assert!(analyze_cn.body_json.contains("地道英文翻译"));

        let trans_cn = build_ai_request(&settings, "终端", AIMode::Translate, None, true).unwrap();
        assert!(trans_cn.body_json.contains("翻译成最常用的地道英文"));
    }

    #[test]
    fn parses_non_sse_error_json_on_finish() {
        let mut parser = SseParser::new();
        let e1 = parser.feed(r#"{"error":{"message":"Invalid API key"}}"#);
        assert!(e1.is_empty());
        let e2 = parser.finish();
        assert_eq!(
            e2,
            vec![SseEvent::Error {
                message: "Invalid API key".to_string()
            }]
        );
    }

    #[test]
    fn builds_request_with_custom_prompt_strips_bearer_and_allows_local_empty_key() {
        let mut settings = AppSettings::default();
        settings.api_key = "Bearer sk-test".to_string();
        settings.custom_prompt = "尽量给科技/开发场景例子".to_string();

        let spec = build_ai_request(&settings, "adopt", AIMode::ExplainWordPlain, Some("Safari"), false)
            .unwrap();
        assert_eq!(spec.url, "https://api.openai.com/v1/chat/completions");
        assert!(spec.body_json.contains("尽量给科技/开发场景例子"));
        assert!(spec.body_json.contains("Safari"));
        assert!(spec
            .headers
            .iter()
            .any(|(k, v)| k == "Authorization" && v == "Bearer sk-test"));

        // Default api.openai.com with empty api_key still returns helpful error
        let default_empty = AppSettings::default();
        assert!(build_ai_request(&default_empty, "adopt", AIMode::ExplainWordPlain, None, false).is_err());

        // Local Ollama/LM Studio with empty api_key succeeds and omits Authorization header
        let mut local = AppSettings::default();
        local.api_base_url = "localhost:11434".to_string();
        local.api_key = String::new();
        let local_spec = build_ai_request(&local, "adopt", AIMode::ExplainWordPlain, None, false).unwrap();
        assert_eq!(local_spec.url, "http://localhost:11434/v1/chat/completions");
        assert!(!local_spec.headers.iter().any(|(k, _)| k == "Authorization"));
    }
}
