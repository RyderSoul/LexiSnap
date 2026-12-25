use std::env;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DictionaryEntry {
    pub word: String,
    pub phonetic: String,
    pub definition: String,
    pub translation: String,
    pub concise_translation: Vec<String>,
    pub pos: String,
    pub collins: i32,
    pub oxford: bool,
    pub tags: Vec<String>,
    pub bnc: i32,
    pub frq: i32,
    pub exchange: String,
    pub exchange_summary: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DictionaryLookupResult {
    pub query: String,
    pub matched_word: String,
    pub lemma: Option<String>,
    pub entry: DictionaryEntry,
    pub base_entry: Option<DictionaryEntry>,
    pub elapsed_micros: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ReverseLookupResult {
    pub query: String,
    pub entries: Vec<DictionaryEntry>,
    pub elapsed_micros: u64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "snake_case")]
pub enum VocabTier {
    Guessing = 1,
    Recognize = 2,
    Active = 3,
    Mastered = 4,
}

impl VocabTier {
    pub fn badge(&self) -> &'static str {
        match self {
            VocabTier::Guessing => "① 靠猜/易串义",
            VocabTier::Recognize => "② 一眼看懂",
            VocabTier::Active => "③ 能主动用",
            VocabTier::Mastered => "④ 拼写熟练",
        }
    }

    pub fn rank(&self) -> u8 {
        *self as u8
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ConfusableEntry {
    pub word: String,
    pub real_meaning: String,
    pub confused_with: String,
    pub distinction: String,
    pub status: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TrackedWordEntry {
    pub raw_term: String,
    pub keys: Vec<String>,
    pub meaning: String,
    pub category: String,
    pub note: String,
    pub tier: VocabTier,
    pub tier_badge: String,
    pub last_seen: String,
    pub next_review: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct InboxEntry {
    pub date: String,
    pub source: String,
    pub term: String,
    pub meaning: String,
    pub status: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
pub struct VocabMatch {
    pub confusable: Option<ConfusableEntry>,
    pub tracked: Option<TrackedWordEntry>,
    pub in_inbox: bool,
    pub vocab_file_available: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
pub struct VocabSummary {
    pub available: bool,
    pub path: String,
    pub confusable_count: usize,
    pub tracked_count: usize,
    pub tier1_count: usize,
    pub tier2_count: usize,
    pub tier3_count: usize,
    pub tier4_count: usize,
    pub inbox_count: usize,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AddInboxStatus {
    Added,
    AlreadyExists,
    FileNotFound,
    SectionNotFound,
    Error,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AddInboxResult {
    pub status: AddInboxStatus,
    pub message: String,
    pub appended_line: Option<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AIMode {
    ExplainWordPlain,
    Translate,
    Polish,
    Summarize,
    ExplainSentencePlain,
    ExplainError,
}

impl AIMode {
    pub fn display_name(&self) -> &'static str {
        match self {
            AIMode::ExplainWordPlain => "词典精解",
            AIMode::Translate => "翻译",
            AIMode::Polish => "润色",
            AIMode::Summarize => "总结",
            AIMode::ExplainSentencePlain => "句法拆解",
            AIMode::ExplainError => "代码/报错",
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum RouteKind {
    LocalThenAi,
    AiDirect,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct QueryRoute {
    pub kind: RouteKind,
    pub default_ai_mode: AIMode,
    pub normalized_query: String,
    pub is_chinese: bool,
    pub word_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct AppSettings {
    pub api_base_url: String,
    pub api_key: String,
    pub model: String,
    pub custom_prompt: String,
    pub auto_stream_ai_for_words: bool,
    pub auto_stream_ai_for_ocr: bool,
    pub vocab_file_path: String,
    pub ecdict_db_path: String,
    pub speech_voice: String,
    pub speech_rate: f32,
    pub hotkey_lookup: String,
    pub hotkey_ocr: String,
    pub hotkey_quick_input: String,
}

pub fn user_home_dir() -> Option<PathBuf> {
    if let Some(home) = env::var_os("HOME").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(home));
    }
    if let Some(profile) = env::var_os("USERPROFILE").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(profile));
    }
    if let (Some(drive), Some(path)) = (
        env::var_os("HOMEDRIVE").filter(|v| !v.is_empty()),
        env::var_os("HOMEPATH").filter(|v| !v.is_empty()),
    ) {
        let mut combined = drive;
        combined.push(path);
        return Some(PathBuf::from(combined));
    }
    None
}

pub fn default_data_dir() -> PathBuf {
    #[cfg(target_os = "macos")]
    {
        if let Some(home) = user_home_dir() {
            return home.join("Library/Application Support/LexiSnap");
        }
        PathBuf::from(".")
    }

    #[cfg(target_os = "windows")]
    {
        if let Some(appdata) = env::var_os("APPDATA").filter(|v| !v.is_empty()) {
            return PathBuf::from(appdata).join("LexiSnap");
        }
        if let Some(home) = user_home_dir() {
            return home.join("AppData").join("Roaming").join("LexiSnap");
        }
        PathBuf::from(".")
    }

    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        if let Some(xdg) = env::var_os("XDG_DATA_HOME").filter(|v| !v.is_empty()) {
            return PathBuf::from(xdg).join("lexisnap");
        }
        if let Some(home) = user_home_dir() {
            return home.join(".local/share/lexisnap");
        }
        PathBuf::from(".")
    }
}

pub fn default_vocab_file_path() -> String {
    user_home_dir()
        .map(|home| {
            home.join("Documents")
                .join("english_coach")
                .join("VOCAB.md")
                .to_string_lossy()
                .to_string()
        })
        .unwrap_or_default()
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            api_base_url: "https://api.openai.com/v1".to_string(),
            api_key: String::new(),
            model: "gpt-4o-mini".to_string(),
            custom_prompt: String::new(),
            auto_stream_ai_for_words: true,
            auto_stream_ai_for_ocr: false,
            vocab_file_path: default_vocab_file_path(),
            ecdict_db_path: String::new(),
            speech_voice: "en-US".to_string(),
            speech_rate: 0.48,
            hotkey_lookup: "opt+d".to_string(),
            hotkey_ocr: "opt+shift+o".to_string(),
            hotkey_quick_input: "opt+shift+l".to_string(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LocalLookupResponse {
    pub query: String,
    pub route: QueryRoute,
    pub dictionary: Option<DictionaryLookupResult>,
    #[serde(default)]
    pub reverse_dictionary: Option<ReverseLookupResult>,
    pub vocab: VocabMatch,
    pub lookup_count: u32,
    pub source_app: Option<String>,
    pub elapsed_micros: u64,
    pub dictionary_available: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DictionaryStatus {
    pub available: bool,
    pub path: String,
    pub entry_count: u64,
    pub is_sample: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AIRequestSpec {
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body_json: String,
    pub mode: AIMode,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum SseEvent {
    Delta { text: String },
    Reasoning { text: String },
    Done,
    Error { message: String },
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LookupHistoryEntry {
    pub term: String,
    pub count: u32,
    pub last_looked_up: String,
}
