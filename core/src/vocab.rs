use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime};

use chrono::Local;

use crate::models::{
    AddInboxResult, AddInboxStatus, ConfusableEntry, InboxEntry, TrackedWordEntry, VocabMatch,
    VocabSummary, VocabTier,
};

static VOCAB_TMP_SEQ: AtomicU64 = AtomicU64::new(0);
static PATH_WRITE_LOCKS: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<()>>>>> = OnceLock::new();

fn global_path_write_lock(canonical_path: &Path) -> Arc<Mutex<()>> {
    let map_mutex = PATH_WRITE_LOCKS.get_or_init(|| Mutex::new(HashMap::new()));
    let mut map = map_mutex.lock().unwrap_or_else(|e| e.into_inner());
    map.entry(canonical_path.to_path_buf())
        .or_insert_with(|| Arc::new(Mutex::new(())))
        .clone()
}

struct SidecarFileLock {
    lock_path: PathBuf,
}

impl SidecarFileLock {
    fn acquire(target_path: &Path) -> Result<Self, String> {
        let parent = target_path.parent().unwrap_or_else(|| Path::new("."));
        let file_name = target_path
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("VOCAB.md");
        let lock_path = parent.join(format!(".{}.lexisnap.lock", file_name));

        for attempt in 0..40u32 {
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&lock_path)
            {
                Ok(mut f) => {
                    let _ = writeln!(f, "pid={}", std::process::id());
                    return Ok(Self { lock_path });
                }
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                    // Clean up stale lock file (>30s old) left by a crashed process
                    if let Ok(meta) = fs::metadata(&lock_path) {
                        if let Ok(modified) = meta.modified() {
                            if SystemTime::now()
                                .duration_since(modified)
                                .map(|age| age > Duration::from_secs(30))
                                .unwrap_or(false)
                            {
                                let _ = fs::remove_file(&lock_path);
                                continue;
                            }
                        }
                    }
                    if attempt == 39 {
                        return Err("VOCAB.md 正在被其他进程写入，请稍后重试".to_string());
                    }
                    std::thread::sleep(Duration::from_millis(25));
                }
                Err(e) => {
                    return Err(format!("无法获取 VOCAB.md 写锁：{}", e));
                }
            }
        }

        Err("VOCAB.md 写锁超时".to_string())
    }
}

impl Drop for SidecarFileLock {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.lock_path);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileIdentityStamp {
    len: u64,
    mtime: Option<SystemTime>,
    #[cfg(unix)]
    dev: u64,
    #[cfg(unix)]
    ino: u64,
}

fn read_file_identity(path: &Path) -> Option<FileIdentityStamp> {
    let meta = fs::metadata(path).ok()?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        Some(FileIdentityStamp {
            len: meta.len(),
            mtime: meta.modified().ok(),
            dev: meta.dev(),
            ino: meta.ino(),
        })
    }
    #[cfg(not(unix))]
    {
        Some(FileIdentityStamp {
            len: meta.len(),
            mtime: meta.modified().ok(),
        })
    }
}

#[derive(Debug, Clone, Default)]
pub struct ParsedVocab {
    pub confusables: Vec<ConfusableEntry>,
    pub confusable_index: HashMap<String, usize>,
    pub tracked: Vec<TrackedWordEntry>,
    pub tracked_index: HashMap<String, usize>,
    pub inbox: Vec<InboxEntry>,
    pub inbox_pending_keys: HashMap<String, usize>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Section {
    None,
    Confusables,
    Tiered,
    Inbox,
}

pub fn parse_vocab_markdown(content: &str) -> ParsedVocab {
    let mut parsed = ParsedVocab::default();
    let mut section = Section::None;
    let mut current_tier: Option<VocabTier> = None;
    let mut in_valid_inbox_table = false;

    for raw_line in content.lines() {
        let line = raw_line.trim();

        if line.starts_with("## ") {
            current_tier = None;
            in_valid_inbox_table = false;
            if line.contains("形近词排雷对照表") {
                section = Section::Confusables;
            } else if line.contains("分层追踪词库") {
                section = Section::Tiered;
            } else if line.contains("待消化生词池") {
                section = Section::Inbox;
            } else {
                section = Section::None;
            }
            continue;
        }

        if section == Section::Tiered && line.starts_with("### ") {
            current_tier = detect_tier(line);
            continue;
        }

        match section {
            Section::Confusables => {
                if let Some(cells) = parse_table_row(line) {
                    if cells.len() >= 5 && !is_header_or_separator(&cells) {
                        let word = strip_backticks(&cells[0]);
                        if !is_placeholder_term(&word) {
                            let keys = split_term_keys(&word);
                            if !keys.is_empty() {
                                let idx = parsed.confusables.len();
                                parsed.confusables.push(ConfusableEntry {
                                    word,
                                    real_meaning: cells[1].trim().to_string(),
                                    confused_with: cells[2].trim().to_string(),
                                    distinction: cells[3].trim().to_string(),
                                    status: cells[4].trim().to_string(),
                                });
                                for k in keys {
                                    parsed.confusable_index.entry(k).or_insert(idx);
                                }
                            }
                        }
                    }
                }
            }
            Section::Tiered => {
                let Some(tier) = current_tier else {
                    continue;
                };
                if let Some(cells) = parse_table_row(line) {
                    if cells.len() >= 2 && !is_header_or_separator(&cells) {
                        let raw_term = strip_backticks(&cells[0]);
                        if !is_placeholder_term(&raw_term) {
                            let keys = split_term_keys(&raw_term);
                            if !keys.is_empty() {
                                let idx = parsed.tracked.len();
                                let entry = TrackedWordEntry {
                                    raw_term,
                                    keys: keys.clone(),
                                    meaning: cells.get(1).cloned().unwrap_or_default(),
                                    category: cells.get(2).cloned().unwrap_or_default(),
                                    note: cells.get(3).cloned().unwrap_or_default(),
                                    tier,
                                    tier_badge: tier.badge().to_string(),
                                    last_seen: cells.get(4).cloned().unwrap_or_default(),
                                    next_review: cells.get(5).cloned().unwrap_or_default(),
                                };
                                parsed.tracked.push(entry);
                                for k in keys {
                                    parsed.tracked_index.entry(k).or_insert(idx);
                                }
                            }
                        }
                    }
                } else if tier == VocabTier::Mastered && line.contains('`') {
                    // Support Tier ④ inline backtick list, e.g. `> `want`、`need`、`help``
                    for token in extract_backtick_tokens(line) {
                        if is_placeholder_term(&token) {
                            continue;
                        }
                        let keys = split_term_keys(&token);
                        if !keys.is_empty() {
                            let idx = parsed.tracked.len();
                            parsed.tracked.push(TrackedWordEntry {
                                raw_term: token,
                                keys: keys.clone(),
                                meaning: String::new(),
                                category: "高频核心主动词".to_string(),
                                note: "已能零提示准确拼写与运用".to_string(),
                                tier,
                                tier_badge: tier.badge().to_string(),
                                last_seen: String::new(),
                                next_review: String::new(),
                            });
                            for k in keys {
                                parsed.tracked_index.entry(k).or_insert(idx);
                            }
                        }
                    }
                }
            }
            Section::Inbox => {
                if let Some(cells) = parse_table_row(line) {
                    if is_inbox_header(&cells) {
                        in_valid_inbox_table = true;
                    } else if is_separator_row(&cells) {
                        // keep current table flag
                    } else if in_valid_inbox_table && cells.len() >= 5 && !is_header_or_separator(&cells) {
                        let term = strip_backticks(&cells[2]);
                        if !is_placeholder_term(&term) {
                            let status = cells[4].trim().to_string();
                            let idx = parsed.inbox.len();
                            parsed.inbox.push(InboxEntry {
                                date: cells[0].trim().to_string(),
                                source: cells[1].trim().to_string(),
                                term: term.clone(),
                                meaning: cells[3].trim().to_string(),
                                status: status.clone(),
                            });
                            if status.contains("待教") || status.is_empty() {
                                for k in split_term_keys(&term) {
                                    parsed.inbox_pending_keys.insert(k, idx);
                                }
                            }
                        }
                    } else if !is_separator_row(&cells) && !is_inbox_header(&cells) && cells.len() < 5 {
                        in_valid_inbox_table = false;
                    }
                } else if !line.is_empty() {
                    in_valid_inbox_table = false;
                }
            }
            Section::None => {}
        }
    }

    parsed
}

fn detect_tier(heading: &str) -> Option<VocabTier> {
    if heading.contains('①') || heading.contains("靠猜") {
        Some(VocabTier::Guessing)
    } else if heading.contains('②') || heading.contains("一眼看懂") {
        Some(VocabTier::Recognize)
    } else if heading.contains('③') || heading.contains("能主动用") {
        Some(VocabTier::Active)
    } else if heading.contains('④') || heading.contains("拼写熟练") {
        Some(VocabTier::Mastered)
    } else {
        None
    }
}

fn parse_table_row(line: &str) -> Option<Vec<String>> {
    let trimmed = line.trim();
    let rest = trimmed.strip_prefix('|')?;

    let mut cells = Vec::new();
    let mut current = String::new();
    let mut chars = rest.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch == '\\' && chars.peek() == Some(&'|') {
            chars.next();
            current.push('|');
        } else if ch == '|' {
            cells.push(current.trim().to_string());
            current.clear();
        } else {
            current.push(ch);
        }
    }
    // If line did not end with an unescaped '|', push the final cell
    let trailing = current.trim();
    if !trailing.is_empty() {
        cells.push(trailing.to_string());
    }

    if cells.len() < 2 {
        return None;
    }
    Some(cells)
}

fn is_header_or_separator(cells: &[String]) -> bool {
    let all_dashes = cells.iter().all(|c| {
        let t = c.trim();
        !t.is_empty() && t.chars().all(|ch| ch == '-' || ch == ':' || ch == ' ')
    });
    if all_dashes {
        return true;
    }
    let first = cells[0].trim();
    matches!(
        first,
        "容易看混的词" | "单词 / 短语" | "收集日期" | "指标"
    )
}

fn strip_backticks(s: &str) -> String {
    s.replace('`', "").trim().to_string()
}

fn is_inbox_header(cells: &[String]) -> bool {
    if cells.len() < 5 {
        return false;
    }
    let c0 = cells[0].trim();
    let c2 = cells[2].trim();
    let c4 = cells[4].trim();
    let has_date = c0.contains("日期") || c0.to_ascii_lowercase().contains("date");
    let has_term = c2.contains("词") || c2.contains("表达") || c2.to_ascii_lowercase().contains("term");
    let has_status = c4.contains("状态") || c4.to_ascii_lowercase().contains("status");
    has_date && has_term && has_status
}

fn is_separator_row(cells: &[String]) -> bool {
    !cells.is_empty()
        && cells.iter().all(|c| {
            let t = c.trim();
            !t.is_empty() && t.chars().all(|ch| ch == '-' || ch == ':' || ch == ' ')
        })
}

fn is_placeholder_term(term: &str) -> bool {
    let cleaned = strip_backticks(term);
    let trimmed = cleaned.trim();
    if trimmed.is_empty()
        || matches!(
            trimmed,
            "—" | "–" | "-" | "--" | "无" | "暂无" | "待补充" | "N/A" | "n/a" | "none" | "None"
        )
        || trimmed.starts_with("（当前")
        || trimmed.starts_with("(当前")
        || trimmed.starts_with("（暂无")
        || trimmed.starts_with("(暂无")
    {
        return true;
    }
    !trimmed.chars().any(|c| c.is_alphanumeric())
}

fn extract_backtick_tokens(line: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut rest = line;
    while let Some(start) = rest.find('`') {
        rest = &rest[start + 1..];
        if let Some(end) = rest.find('`') {
            let token = rest[..end].trim();
            if !token.is_empty() {
                tokens.push(token.to_string());
            }
            rest = &rest[end + 1..];
        } else {
            break;
        }
    }
    tokens
}

fn normalize_key(s: &str) -> String {
    strip_backticks(s)
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase()
}

fn split_term_keys(raw_term: &str) -> Vec<String> {
    let mut keys = Vec::new();
    let full = normalize_key(raw_term);
    if !full.is_empty() {
        keys.push(full.clone());
    }
    if raw_term.contains('/') {
        for part in raw_term.split('/') {
            let k = normalize_key(part);
            if !k.is_empty() && !keys.contains(&k) {
                keys.push(k);
            }
        }
    }
    keys
}

fn sanitize_table_cell(raw: &str) -> String {
    raw.replace('|', "／")
        .replace('\r', " ")
        .replace('\n', " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

struct LineSpan<'a> {
    end: usize,
    text: &'a str,
    eol: &'a str,
}

fn scan_line_spans(content: &str) -> Vec<LineSpan<'_>> {
    let mut spans = Vec::new();
    let bytes = content.as_bytes();
    let mut i = 0usize;
    while i < bytes.len() {
        let start = i;
        while i < bytes.len() && bytes[i] != b'\n' {
            i += 1;
        }
        let has_nl = i < bytes.len() && bytes[i] == b'\n';
        let end = if has_nl { i + 1 } else { i };
        let raw_line = &content[start..end];
        let (text, eol) = if let Some(stripped) = raw_line.strip_suffix("\r\n") {
            (stripped, "\r\n")
        } else if let Some(stripped) = raw_line.strip_suffix('\n') {
            (stripped, "\n")
        } else {
            (raw_line, "")
        };
        spans.push(LineSpan {
            end,
            text,
            eol,
        });
        i = end;
    }
    spans
}

/// Safely appends a single row to the end of the `## 待消化生词池` 5-column Markdown table
/// using raw byte-offset splicing so every other byte (including mixed LF/CRLF) stays untouched.
pub fn append_to_inbox<P: AsRef<Path>>(
    path: P,
    date_override: Option<&str>,
    source: &str,
    term: &str,
    meaning: &str,
) -> AddInboxResult {
    let path = path.as_ref();
    if !path.exists() {
        return AddInboxResult {
            status: AddInboxStatus::FileNotFound,
            message: format!("未找到词库文件：{}", path.display()),
            appended_line: None,
        };
    }

    let clean_term = sanitize_table_cell(&strip_backticks(term));
    if clean_term.is_empty() || is_placeholder_term(&clean_term) {
        return AddInboxResult {
            status: AddInboxStatus::Error,
            message: "词汇内容为空或为占位符，无法加入生词池".to_string(),
            appended_line: None,
        };
    }

    // Resolve symlinks first so lock coordination & atomic rename operate on the real target file
    let target_path = fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let path_lock = global_path_write_lock(&target_path);
    let _in_proc_guard = path_lock.lock().unwrap_or_else(|e| e.into_inner());
    let _file_lock = match SidecarFileLock::acquire(&target_path) {
        Ok(lock) => lock,
        Err(msg) => {
            return AddInboxResult {
                status: AddInboxStatus::Error,
                message: msg,
                appended_line: None,
            }
        }
    };

    for attempt in 0..3u32 {
        let before_stamp = read_file_identity(&target_path);
        let content = match fs::read_to_string(&target_path) {
            Ok(c) => c,
            Err(e) => {
                return AddInboxResult {
                    status: AddInboxStatus::Error,
                    message: format!("读取 VOCAB.md 失败：{}", e),
                    appended_line: None,
                }
            }
        };

        let spans = scan_line_spans(&content);

        // Locate `## 待消化生词池`
        let Some(section_idx) = spans
            .iter()
            .position(|l| l.text.trim_start().starts_with("## ") && l.text.contains("待消化生词池"))
        else {
            return AddInboxResult {
                status: AddInboxStatus::SectionNotFound,
                message: "VOCAB.md 中未找到 `## 待消化生词池` 段落".to_string(),
                appended_line: None,
            };
        };

        // Determine end of section (next `## ` or EOF)
        let section_end = spans
            .iter()
            .enumerate()
            .skip(section_idx + 1)
            .find(|(_, l)| l.text.trim_start().starts_with("## "))
            .map(|(i, _)| i)
            .unwrap_or(spans.len());

        // Locate the exact 5-column inbox table (header + separator) inside section
        let mut matched_tables: Vec<(usize, usize)> = Vec::new();
        for i in (section_idx + 1)..section_end.saturating_sub(1) {
            if let (Some(header_cells), Some(sep_cells)) =
                (parse_table_row(spans[i].text), parse_table_row(spans[i + 1].text))
            {
                if is_inbox_header(&header_cells)
                    && is_separator_row(&sep_cells)
                    && sep_cells.len() >= 5
                {
                    matched_tables.push((i, i + 1));
                }
            }
        }

        if matched_tables.is_empty() {
            return AddInboxResult {
                status: AddInboxStatus::SectionNotFound,
                message: "`## 待消化生词池` 段落中未找到标准 5 列生词池表格".to_string(),
                appended_line: None,
            };
        }
        if matched_tables.len() > 1 {
            return AddInboxResult {
                status: AddInboxStatus::SectionNotFound,
                message: "`## 待消化生词池` 段落中存在多个生词池表格，拒绝写入以避免破坏结构".to_string(),
                appended_line: None,
            };
        }

        let (header_idx, sep_idx) = matched_tables[0];

        // Scan existing table rows after separator, checking duplicates using split_term_keys
        let new_keys = split_term_keys(&clean_term);
        let mut last_row_idx = sep_idx;
        let mut row_idx = sep_idx + 1;
        while row_idx < section_end {
            let trimmed = spans[row_idx].text.trim();
            if !trimmed.starts_with('|') {
                break;
            }
            if let Some(cells) = parse_table_row(trimmed) {
                if cells.len() >= 5 {
                    let existing_term = strip_backticks(&cells[2]);
                    let status = cells[4].trim();
                    if !is_placeholder_term(&existing_term)
                        && (status.contains("待教") || status.is_empty())
                    {
                        let existing_keys = split_term_keys(&existing_term);
                        if existing_keys
                            .iter()
                            .any(|ek| new_keys.iter().any(|nk| nk == ek))
                        {
                            return AddInboxResult {
                                status: AddInboxStatus::AlreadyExists,
                                message: format!("「{}」已在待消化生词池中", clean_term),
                                appended_line: None,
                            };
                        }
                    }
                }
            }
            last_row_idx = row_idx;
            row_idx += 1;
        }

        let date_str = match date_override {
            Some(d) if !d.trim().is_empty() => sanitize_table_cell(d),
            _ => Local::now().format("%Y-%m-%d").to_string(),
        };
        let clean_source = {
            let s = sanitize_table_cell(source);
            if s.is_empty() {
                "LexiSnap".to_string()
            } else {
                s
            }
        };
        let clean_meaning = {
            let m = sanitize_table_cell(meaning);
            if m.is_empty() {
                "—".to_string()
            } else {
                m
            }
        };

        let new_row = format!(
            "| {} | {} | {} | {} | 待教 |",
            date_str, clean_source, clean_term, clean_meaning
        );

        // Preserve exact line endings of the target table and every byte outside the splice point
        let table_eol = if !spans[last_row_idx].eol.is_empty() {
            spans[last_row_idx].eol
        } else if !spans[header_idx].eol.is_empty() {
            spans[header_idx].eol
        } else if content.contains("\r\n") {
            "\r\n"
        } else {
            "\n"
        };

        let insert_byte = spans[last_row_idx].end;
        let mut updated = String::with_capacity(content.len() + new_row.len() + 4);
        updated.push_str(&content[..insert_byte]);
        if spans[last_row_idx].eol.is_empty() {
            // Last table row was at EOF without trailing newline
            updated.push_str(table_eol);
            updated.push_str(&new_row);
        } else {
            updated.push_str(&new_row);
            updated.push_str(table_eol);
        }
        updated.push_str(&content[insert_byte..]);

        let existing_perms = fs::metadata(&target_path).ok().map(|m| m.permissions());

        // Atomic write in target's directory
        let parent = target_path.parent().unwrap_or_else(|| Path::new("."));
        let seq = VOCAB_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp_name = format!(
            ".lexisnap_vocab_{}_{}_{}.tmp",
            std::process::id(),
            seq,
            Local::now().timestamp_nanos_opt().unwrap_or(0)
        );
        let tmp_path = parent.join(tmp_name);

        let write_res = (|| -> std::io::Result<()> {
            let mut file = File::create(&tmp_path)?;
            file.write_all(updated.as_bytes())?;
            file.sync_all()?;
            Ok(())
        })();

        if let Err(e) = write_res {
            let _ = fs::remove_file(&tmp_path);
            return AddInboxResult {
                status: AddInboxStatus::Error,
                message: format!("写入临时文件失败：{}", e),
                appended_line: None,
            };
        }

        if let Some(perms) = existing_perms {
            let _ = fs::set_permissions(&tmp_path, perms);
        }

        // Re-check file identity before atomic rename to detect concurrent external editor saves
        if before_stamp.is_some() && read_file_identity(&target_path) != before_stamp {
            let _ = fs::remove_file(&tmp_path);
            if attempt < 2 {
                continue;
            }
            return AddInboxResult {
                status: AddInboxStatus::Error,
                message: "VOCAB.md 在写入期间被外部修改，已中止保存以免覆盖，请重试".to_string(),
                appended_line: None,
            };
        }

        if let Err(e) = rename_with_retry(&tmp_path, &target_path) {
            let _ = fs::remove_file(&tmp_path);
            return AddInboxResult {
                status: AddInboxStatus::Error,
                message: format!("原子保存 VOCAB.md 失败：{}", e),
                appended_line: None,
            };
        }

        return AddInboxResult {
            status: AddInboxStatus::Added,
            message: format!("已加入待消化生词池：{}", clean_term),
            appended_line: Some(new_row),
        };
    }

    AddInboxResult {
        status: AddInboxStatus::Error,
        message: "写入 VOCAB.md 重试失败".to_string(),
        appended_line: None,
    }
}

fn rename_with_retry(from: &Path, to: &Path) -> std::io::Result<()> {
    let mut last_err = None;
    for attempt in 0..5u32 {
        match fs::rename(from, to) {
            Ok(()) => return Ok(()),
            Err(e) => {
                let is_retryable = cfg!(windows)
                    && (e.kind() == std::io::ErrorKind::PermissionDenied
                        || matches!(e.raw_os_error(), Some(5) | Some(32) | Some(33)));
                if !is_retryable || attempt == 4 {
                    return Err(e);
                }
                last_err = Some(e);
                std::thread::sleep(Duration::from_millis(20 * (1u64 << attempt)));
            }
        }
    }
    Err(last_err.unwrap_or_else(|| std::io::Error::other("rename failed")))
}

struct CachedVocab {
    path: PathBuf,
    file_stamp: Option<(u64, SystemTime)>,
    parsed: ParsedVocab,
    available: bool,
}

pub struct VocabService {
    cache: Mutex<CachedVocab>,
    write_lock: Mutex<()>,
}

impl VocabService {
    pub fn new<P: AsRef<Path>>(path: P) -> Self {
        Self {
            cache: Mutex::new(CachedVocab {
                path: path.as_ref().to_path_buf(),
                file_stamp: None,
                parsed: ParsedVocab::default(),
                available: false,
            }),
            write_lock: Mutex::new(()),
        }
    }

    pub fn set_path<P: AsRef<Path>>(&self, path: P) {
        if let Ok(mut guard) = self.cache.lock() {
            let new_path = path.as_ref().to_path_buf();
            if guard.path != new_path {
                guard.path = new_path;
                guard.file_stamp = None;
                guard.parsed = ParsedVocab::default();
                guard.available = false;
            }
        }
    }

    fn refresh_if_needed(guard: &mut CachedVocab) {
        if guard.path.as_os_str().is_empty() || !guard.path.exists() {
            guard.available = false;
            guard.file_stamp = None;
            guard.parsed = ParsedVocab::default();
            return;
        }

        let current_stamp = fs::metadata(&guard.path)
            .ok()
            .and_then(|m| m.modified().ok().map(|mtime| (m.len(), mtime)));

        if guard.available && current_stamp.is_some() && guard.file_stamp == current_stamp {
            return;
        }

        match fs::read_to_string(&guard.path) {
            Ok(content) => {
                guard.parsed = parse_vocab_markdown(&content);
                guard.file_stamp = current_stamp;
                guard.available = true;
            }
            Err(_) => {
                guard.available = false;
                guard.file_stamp = None;
                guard.parsed = ParsedVocab::default();
            }
        }
    }

    pub fn lookup(&self, candidates: &[String]) -> VocabMatch {
        let Ok(mut guard) = self.cache.lock() else {
            return VocabMatch::default();
        };
        Self::refresh_if_needed(&mut guard);

        if !guard.available {
            return VocabMatch::default();
        }

        let mut result = VocabMatch {
            confusable: None,
            tracked: None,
            in_inbox: false,
            vocab_file_available: true,
        };

        for raw in candidates {
            let key = normalize_key(raw);
            if key.is_empty() {
                continue;
            }
            if result.confusable.is_none() {
                if let Some(&idx) = guard.parsed.confusable_index.get(&key) {
                    result.confusable = guard.parsed.confusables.get(idx).cloned();
                }
            }
            if result.tracked.is_none() {
                if let Some(&idx) = guard.parsed.tracked_index.get(&key) {
                    result.tracked = guard.parsed.tracked.get(idx).cloned();
                }
            }
            if !result.in_inbox && guard.parsed.inbox_pending_keys.contains_key(&key) {
                result.in_inbox = true;
            }
        }

        result
    }

    pub fn summary(&self) -> VocabSummary {
        let Ok(mut guard) = self.cache.lock() else {
            return VocabSummary::default();
        };
        Self::refresh_if_needed(&mut guard);

        let mut tier1 = 0;
        let mut tier2 = 0;
        let mut tier3 = 0;
        let mut tier4 = 0;
        for item in &guard.parsed.tracked {
            match item.tier {
                VocabTier::Guessing => tier1 += 1,
                VocabTier::Recognize => tier2 += 1,
                VocabTier::Active => tier3 += 1,
                VocabTier::Mastered => tier4 += 1,
            }
        }

        VocabSummary {
            available: guard.available,
            path: guard.path.to_string_lossy().to_string(),
            confusable_count: guard.parsed.confusables.len(),
            tracked_count: guard.parsed.tracked.len(),
            tier1_count: tier1,
            tier2_count: tier2,
            tier3_count: tier3,
            tier4_count: tier4,
            inbox_count: guard.parsed.inbox.len(),
        }
    }

    pub fn add_to_inbox(
        &self,
        date_override: Option<&str>,
        source: &str,
        term: &str,
        meaning: &str,
    ) -> AddInboxResult {
        let Ok(_write_guard) = self.write_lock.lock() else {
            return AddInboxResult {
                status: AddInboxStatus::Error,
                message: "写入锁状态异常".to_string(),
                appended_line: None,
            };
        };

        let path = {
            let Ok(guard) = self.cache.lock() else {
                return AddInboxResult {
                    status: AddInboxStatus::Error,
                    message: "锁状态异常".to_string(),
                    appended_line: None,
                };
            };
            guard.path.clone()
        };

        let res = append_to_inbox(&path, date_override, source, term, meaning);
        if res.status == AddInboxStatus::Added {
            if let Ok(mut guard) = self.cache.lock() {
                guard.file_stamp = None;
                Self::refresh_if_needed(&mut guard);
            }
        }
        res
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE_VOCAB: &str = r#"# 个人词库与词汇量看板（VOCAB）

## 形近词排雷对照表（个人高频阅读坑）

| 容易看混的词 | 真实意思 | 你容易串成的词 | 一句话区分 | 状态(排雷中/已攻克) |
| --- | --- | --- | --- | --- |
| `adopt` | 采纳 / 选用 | `adapt`（适应/适配） | 中间 **`o`** 想 **Option** = **选用/采纳** | 排雷中 |
| `efficient` | 高效的（省电/省力） | `effective`（有效的） | 苹果发布会夸芯片省电快用 `efficient` | 复测1次通过 |

---

## 分层追踪词库

### ① 靠猜 / 易串义（优先排雷与激活）

| 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 / 卡点 | 最近出现 | 下次复现 |
| --- | --- | --- | --- | --- | --- |
| `adopt` | 采纳 / 选用 | 外企/文档 | 与 `adapt` 猜反 | 2026-12-24 | 2026-12-25 |

### ② 一眼看懂（已验证认识）

| 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
| --- | --- | --- | --- | --- | --- |
| `affect / effect` | 影响（动）/ 效果（名） | 外企/文档 | Action vs End | 2026-12-24 | 2026-12-27 |

### ③ 能主动用

| 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
| --- | --- | --- | --- | --- | --- |
| `battery life` | 电池续航 | 数码 | 主动完整用出 | 2026-12-24 | 2026-12-27 |

### ④ 拼写熟练（高频稳固主动词）

> 已在多次实战中零提示准确拼写与运用（3 个）：
> `want`、`need`、`have a nice day`

---

## 待消化生词池（截图 / 日常收集）

> 平时发截图或日常遇到的生词会暂存在这里。

| 收集日期 | 来源/场景 | 词汇或表达 | 语境中文意思 | 状态(待教/已转入主表) |
| --- | --- | --- | --- | --- |
"#;

    #[test]
    fn parses_confusables_all_four_tiers_and_slash_keys() {
        let parsed = parse_vocab_markdown(SAMPLE_VOCAB);
        assert_eq!(parsed.confusables.len(), 2);
        assert!(parsed.confusable_index.contains_key("adopt"));
        assert!(parsed.confusable_index.contains_key("efficient"));

        assert!(parsed.tracked_index.contains_key("adopt"));
        assert_eq!(
            parsed.tracked[parsed.tracked_index["adopt"]].tier,
            VocabTier::Guessing
        );
        // Slash-separated term matches both halves
        assert!(parsed.tracked_index.contains_key("affect"));
        assert!(parsed.tracked_index.contains_key("effect"));
        assert_eq!(
            parsed.tracked[parsed.tracked_index["effect"]].tier,
            VocabTier::Recognize
        );
        // Tier ③ phrase
        assert!(parsed.tracked_index.contains_key("battery life"));
        assert_eq!(
            parsed.tracked[parsed.tracked_index["battery life"]].tier,
            VocabTier::Active
        );
        // Tier ④ blockquote list
        assert!(parsed.tracked_index.contains_key("want"));
        assert!(parsed.tracked_index.contains_key("have a nice day"));
        assert_eq!(
            parsed.tracked[parsed.tracked_index["want"]].tier,
            VocabTier::Mastered
        );
    }

    #[test]
    fn safely_appends_to_inbox_in_temp_copy_preserving_other_sections() {
        let dir = std::env::temp_dir().join(format!("lexisnap_vocab_test_{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let temp_file = dir.join("VOCAB.md");
        fs::write(&temp_file, SAMPLE_VOCAB).unwrap();

        let service = VocabService::new(&temp_file);
        let m = service.lookup(&["adopted".to_string(), "adopt".to_string()]);
        assert!(m.vocab_file_available);
        assert_eq!(m.confusable.unwrap().word, "adopt");
        assert_eq!(m.tracked.unwrap().tier, VocabTier::Guessing);
        assert!(!m.in_inbox);

        // Append first item (with a pipe in meaning to verify sanitization)
        let r1 = service.add_to_inbox(
            Some("2026-12-25"),
            "Safari",
            "resilient",
            "有韧性的 | 抗压的",
        );
        assert_eq!(r1.status, AddInboxStatus::Added);
        assert_eq!(
            r1.appended_line.as_deref(),
            Some("| 2026-12-25 | Safari | resilient | 有韧性的 ／ 抗压的 | 待教 |")
        );

        // Verify original content before appended row is byte-for-byte identical
        let after = fs::read_to_string(&temp_file).unwrap();
        assert!(after.starts_with(SAMPLE_VOCAB));
        assert_eq!(
            after,
            format!(
                "{}| 2026-12-25 | Safari | resilient | 有韧性的 ／ 抗压的 | 待教 |\n",
                SAMPLE_VOCAB
            )
        );

        // Duplicate check
        let r2 = service.add_to_inbox(Some("2026-12-25"), "Safari", "Resilient", "有韧性的");
        assert_eq!(r2.status, AddInboxStatus::AlreadyExists);

        // Lookup now reports in_inbox == true
        let m2 = service.lookup(&["resilient".to_string()]);
        assert!(m2.in_inbox);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn degrades_gracefully_when_vocab_file_missing() {
        let service = VocabService::new("/nonexistent/path/VOCAB.md");
        let m = service.lookup(&["adopt".to_string()]);
        assert!(!m.vocab_file_available);
        assert!(m.confusable.is_none());
        assert!(m.tracked.is_none());

        let summary = service.summary();
        assert!(!summary.available);
        assert_eq!(summary.tracked_count, 0);

        let res = service.add_to_inbox(Some("2026-12-25"), "Safari", "test", "测试");
        assert_eq!(res.status, AddInboxStatus::FileNotFound);
    }

    #[test]
    fn ignores_placeholders_strips_all_backticks_honors_escaped_pipes_and_splits_keys() {
        let md = r#"## 形近词排雷对照表

| 容易看混的词 | 真实意思 | 你容易串成的词 | 一句话区分 | 状态 |
| --- | --- | --- | --- | --- |
| `affect` / `effect` | 影响 \| 效果 | 彼此 | Action vs End | 排雷中 |
| （当前已清零） | — | — | — | — |

## 分层追踪词库

### ① 靠猜 / 易串义

| 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
| --- | --- | --- | --- | --- | --- |
| （当前已清零） | — | — | — | — | — |
| — | — | — | — | — | — |

### ② 一眼看懂

| 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
| --- | --- | --- | --- | --- | --- |
| `launch` / `lunch` | 发布 \| 午餐 | 职场 | 区分发音 | 2026-12-24 | 2026-12-27 |

## 待消化生词池

| 收集日期 | 来源/场景 | 词汇或表达 | 语境中文意思 | 状态 |
| --- | --- | --- | --- | --- |
| 2026-12-25 | Safari | `foo` / `bar` | 测试 \| 示例 | 待教 |
| — | — | — | — | — |
"#;
        let parsed = parse_vocab_markdown(md);
        // Placeholder rows must not inflate counts
        assert_eq!(parsed.confusables.len(), 1);
        assert_eq!(parsed.confusables[0].word, "affect / effect");
        assert_eq!(parsed.confusables[0].real_meaning, "影响 | 效果");
        assert!(parsed.confusable_index.contains_key("affect"));
        assert!(parsed.confusable_index.contains_key("effect"));

        assert_eq!(parsed.tracked.len(), 1);
        assert!(parsed.tracked_index.contains_key("launch"));
        assert!(parsed.tracked_index.contains_key("lunch"));
        assert_eq!(parsed.tracked[0].meaning, "发布 | 午餐");

        assert_eq!(parsed.inbox.len(), 1);
        assert!(parsed.inbox_pending_keys.contains_key("foo"));
        assert!(parsed.inbox_pending_keys.contains_key("bar"));

        // Inbox dedup must recognize split slash keys
        let dir = std::env::temp_dir().join(format!("lexisnap_vocab_dedup_{}", std::process::id()));
        let _ = fs::create_dir_all(&dir);
        let file = dir.join("VOCAB.md");
        fs::write(&file, md).unwrap();
        let dup = append_to_inbox(&file, Some("2026-12-25"), "Safari", "bar", "示例");
        assert_eq!(dup.status, AddInboxStatus::AlreadyExists);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn concurrent_add_to_inbox_never_loses_rows() {
        use std::sync::Arc;

        let dir = std::env::temp_dir().join(format!("lexisnap_vocab_conc_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("VOCAB.md");
        fs::write(&file, SAMPLE_VOCAB).unwrap();

        let service = Arc::new(VocabService::new(&file));
        let mut handles = Vec::new();
        for i in 0..8 {
            let svc = Arc::clone(&service);
            handles.push(std::thread::spawn(move || {
                let term = format!("word{}", i);
                let res = svc.add_to_inbox(Some("2026-12-25"), "Test", &term, "含义");
                assert_eq!(res.status, AddInboxStatus::Added);
            }));
        }
        for h in handles {
            h.join().unwrap();
        }

        let summary = service.summary();
        assert_eq!(summary.inbox_count, 8);
        let content = fs::read_to_string(&file).unwrap();
        for i in 0..8 {
            assert!(content.contains(&format!("| word{} |", i)));
        }

        let _ = fs::remove_dir_all(&dir);
    }

    #[cfg(unix)]
    #[test]
    fn append_to_inbox_preserves_symlink() {
        use std::os::unix::fs::symlink;

        let dir = std::env::temp_dir().join(format!("lexisnap_vocab_sym_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let real_file = dir.join("real_VOCAB.md");
        let link_file = dir.join("link_VOCAB.md");
        fs::write(&real_file, SAMPLE_VOCAB).unwrap();
        symlink(&real_file, &link_file).unwrap();

        let service = VocabService::new(&link_file);
        let res = service.add_to_inbox(Some("2026-12-25"), "Safari", "resilient", "有韧性的");
        assert_eq!(res.status, AddInboxStatus::Added);

        // Link must remain a symlink pointing to real_file, and real_file must contain the new row
        assert!(fs::symlink_metadata(&link_file).unwrap().file_type().is_symlink());
        assert!(fs::read_to_string(&real_file).unwrap().contains("| resilient |"));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn targets_exact_5col_inbox_table_preserves_mixed_crlf_and_handles_chinese_terms() {
        let dir = std::env::temp_dir().join(format!("lexisnap_vocab_astra_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("VOCAB.md");

        // Top section uses CRLF, inbox section uses LF + has a 2-column summary table BEFORE the 5-column inbox table
        let mixed = concat!(
            "# VOCAB\r\n",
            "\r\n",
            "## 待消化生词池（截图 / 日常收集）\n",
            "\n",
            "| 统计 | 数量 |\n",
            "| --- | --- |\n",
            "| 待消化 | 0 |\n",
            "\n",
            "| 收集日期 | 来源/场景 | 词汇或表达 | 语境中文意思 | 状态(待教/已转入主表) |\n",
            "| --- | --- | --- | --- | --- |\n",
            "\n",
            "## 附录\r\n",
            "保留 CRLF 原样\r\n",
        );
        fs::write(&file, mixed).unwrap();

        let service = VocabService::new(&file);

        // Save pure-Chinese term ("电池续航")
        let r1 = service.add_to_inbox(Some("2026-12-25"), "Safari", "电池续航", "battery life");
        assert_eq!(r1.status, AddInboxStatus::Added);

        // Second save of same pure-Chinese term MUST deduplicate
        let r2 = service.add_to_inbox(Some("2026-12-25"), "Safari", "电池续航", "battery life");
        assert_eq!(r2.status, AddInboxStatus::AlreadyExists);

        // Parser must include pure-Chinese term and skip the 2-column stats table
        let summary = service.summary();
        assert_eq!(summary.inbox_count, 1);
        assert!(service.lookup(&["电池续航".to_string()]).in_inbox);

        // Verify byte-exact CRLF preservation outside the 5-col table AND row placed in 5-col table
        let updated = fs::read_to_string(&file).unwrap();
        assert!(updated.starts_with("# VOCAB\r\n\r\n## 待消化生词池"));
        assert!(updated.ends_with("\n## 附录\r\n保留 CRLF 原样\r\n"));
        assert!(updated.contains("| 待消化 | 0 |\n\n| 收集日期 |"));
        assert!(updated.contains("| 2026-12-25 | Safari | 电池续航 | battery life | 待教 |\n\n## 附录\r\n"));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn independent_vocab_services_concurrent_writes_never_lose_rows() {
        let dir = std::env::temp_dir().join(format!("lexisnap_vocab_indep_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let file = dir.join("VOCAB.md");
        fs::write(&file, SAMPLE_VOCAB).unwrap();

        let mut handles = Vec::new();
        for i in 0..6 {
            let p = file.clone();
            handles.push(std::thread::spawn(move || {
                // Separate VocabService instance per thread (simulating multiple engines)
                let svc = VocabService::new(&p);
                let term = format!("indep{}", i);
                let res = svc.add_to_inbox(Some("2026-12-25"), "Test", &term, "含义");
                assert_eq!(res.status, AddInboxStatus::Added);
            }));
        }
        for h in handles {
            h.join().unwrap();
        }

        let verifier = VocabService::new(&file);
        assert_eq!(verifier.summary().inbox_count, 6);
        let content = fs::read_to_string(&file).unwrap();
        for i in 0..6 {
            assert!(content.contains(&format!("| indep{} |", i)));
        }

        let _ = fs::remove_dir_all(&dir);
    }
}
