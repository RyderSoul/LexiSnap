use std::cmp::Reverse;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Instant;

use rusqlite::{Connection, OpenFlags, OptionalExtension};

use crate::lemmatizer::{candidate_lemmas, parse_exchange};
use crate::models::{DictionaryEntry, DictionaryLookupResult, DictionaryStatus, ReverseLookupResult};

struct ReverseIndexEntry {
    word: String,
    translation: String,
    base_score: i32,
}

pub struct EcdictRepository {
    db_path: PathBuf,
    entry_count: u64,
    conn: Mutex<Connection>,
    reverse_index: Mutex<Option<Vec<ReverseIndexEntry>>>,
}

impl EcdictRepository {
    pub fn open<P: AsRef<Path>>(path: P) -> Result<Self, String> {
        let db_path = path.as_ref().to_path_buf();
        if !db_path.exists() {
            return Err(format!("ECDICT database not found: {}", db_path.display()));
        }
        let conn = Connection::open_with_flags(
            &db_path,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )
        .map_err(|e| format!("Failed to open ECDICT SQLite DB: {}", e))?;

        // Read-only tuning for sub-millisecond queries
        let _ = conn.execute_batch("PRAGMA cache_size = -8000; PRAGMA temp_store = MEMORY;");

        // Validate required `stardict` schema & columns so arbitrary SQLite files are rejected cleanly
        conn.prepare(
            "SELECT word, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange \
             FROM stardict LIMIT 1",
        )
        .map_err(|e| format!("Invalid ECDICT schema (missing stardict table or columns): {}", e))?;

        let entry_count: u64 = conn
            .query_row("SELECT COUNT(*) FROM stardict", [], |row| row.get::<_, i64>(0))
            .map_err(|e| format!("Failed to count ECDICT entries: {}", e))?
            .max(0) as u64;

        Ok(Self {
            db_path,
            entry_count,
            conn: Mutex::new(conn),
            reverse_index: Mutex::new(None),
        })
    }

    pub fn path(&self) -> &Path {
        &self.db_path
    }

    pub fn status(&self) -> DictionaryStatus {
        DictionaryStatus {
            available: true,
            path: self.db_path.to_string_lossy().to_string(),
            entry_count: self.entry_count,
            is_sample: self.entry_count < 10_000,
        }
    }

    pub fn lookup(&self, raw_query: &str) -> Option<DictionaryLookupResult> {
        let started = Instant::now();
        let cleaned = normalize_word_query(raw_query);
        if cleaned.is_empty() {
            return None;
        }

        let conn = self.conn.lock().ok()?;

        // 1. Direct exact (case-insensitive) match
        if let Some(entry) = query_exact(&conn, &cleaned) {
            let exchange = parse_exchange(&entry.exchange);
            let mut lemma = None;
            let mut base_entry = None;

            if let Some(ref base_word) = exchange.lemma {
                if !base_word.eq_ignore_ascii_case(&entry.word) {
                    lemma = Some(base_word.clone());
                    base_entry = query_exact(&conn, base_word);
                }
            }

            return Some(DictionaryLookupResult {
                query: raw_query.trim().to_string(),
                matched_word: entry.word.clone(),
                lemma,
                entry,
                base_entry,
                elapsed_micros: started.elapsed().as_micros() as u64,
            });
        }

        // 2. Lemmatizer fallback candidates (e.g., adopted -> adopt, efficiently -> efficient)
        for candidate in candidate_lemmas(&cleaned) {
            if let Some(entry) = query_exact(&conn, &candidate) {
                let matched_word = entry.word.clone();
                return Some(DictionaryLookupResult {
                    query: raw_query.trim().to_string(),
                    matched_word: matched_word.clone(),
                    lemma: Some(matched_word),
                    entry,
                    base_entry: None,
                    elapsed_micros: started.elapsed().as_micros() as u64,
                });
            }
        }

        None
    }

    /// Offline Chinese -> English reverse lookup using a lazy compact in-memory core index
    /// (typically <2ms warm on the full 770k ECDICT database) with bounded SQLite fallback
    /// for rare tail terms.
    pub fn lookup_reverse_chinese(&self, raw_query: &str, limit: usize) -> Option<ReverseLookupResult> {
        let started = Instant::now();
        let query = normalize_chinese_query(raw_query);
        if query.is_empty() || limit == 0 || !query.chars().any(is_cjk_ideograph) {
            return None;
        }

        self.ensure_reverse_index();

        let mut scored_words: Vec<(i32, usize, String)> = Vec::new();
        if let Ok(index_guard) = self.reverse_index.lock() {
            if let Some(ref index) = *index_guard {
                for item in index {
                    if !item.translation.contains(&query) {
                        continue;
                    }
                    if let Some(match_score) = score_chinese_translation(&item.translation, &query) {
                        let total = match_score + item.base_score;
                        scored_words.push((total, item.word.len(), item.word.clone()));
                    }
                }
            }
        }

        scored_words.sort_by(|a, b| {
            b.0.cmp(&a.0)
                .then_with(|| a.1.cmp(&b.1))
                .then_with(|| a.2.cmp(&b.2))
        });

        let mut top_words: Vec<String> = Vec::new();
        for (_, _, word) in scored_words {
            if !top_words.iter().any(|w| w.eq_ignore_ascii_case(&word)) {
                top_words.push(word);
                if top_words.len() >= limit {
                    break;
                }
            }
        }

        let conn = self.conn.lock().ok()?;

        // Fallback to bounded SQLite scan for rare tail words outside the core vocabulary index
        if top_words.is_empty() && self.entry_count > 50_000 {
            top_words = query_reverse_fallback_sqlite(&conn, &query, limit);
        }

        if top_words.is_empty() {
            return None;
        }

        let mut entries = Vec::with_capacity(top_words.len());
        for word in &top_words {
            if let Some(entry) = query_exact(&conn, word) {
                entries.push(entry);
            }
        }

        if entries.is_empty() {
            return None;
        }

        Some(ReverseLookupResult {
            query,
            entries,
            elapsed_micros: started.elapsed().as_micros() as u64,
        })
    }

    fn ensure_reverse_index(&self) {
        let already_built = self
            .reverse_index
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(true);
        if already_built {
            return;
        }

        let built = {
            let Ok(conn) = self.conn.lock() else {
                return;
            };
            build_reverse_index(&conn, self.entry_count)
        };

        if let Ok(mut guard) = self.reverse_index.lock() {
            if guard.is_none() {
                *guard = Some(built);
            }
        }
    }
}

fn build_reverse_index(conn: &Connection, entry_count: u64) -> Vec<ReverseIndexEntry> {
    let sql = if entry_count <= 50_000 {
        "SELECT word, COALESCE(translation, ''), COALESCE(collins, 0), COALESCE(oxford, 0), \
         COALESCE(tag, ''), COALESCE(bnc, 0), COALESCE(frq, 0), COALESCE(exchange, '') \
         FROM stardict \
         WHERE translation IS NOT NULL AND translation != ''"
    } else {
        "SELECT word, COALESCE(translation, ''), COALESCE(collins, 0), COALESCE(oxford, 0), \
         COALESCE(tag, ''), COALESCE(bnc, 0), COALESCE(frq, 0), COALESCE(exchange, '') \
         FROM stardict \
         WHERE translation IS NOT NULL AND translation != '' \
           AND ( \
             CAST(oxford AS INTEGER) = 1 \
             OR CAST(collins AS INTEGER) > 0 \
             OR (tag IS NOT NULL AND tag != '') \
             OR (CAST(frq AS INTEGER) > 0 AND CAST(frq AS INTEGER) <= 25000) \
             OR (CAST(bnc AS INTEGER) > 0 AND CAST(bnc AS INTEGER) <= 25000) \
           )"
    };

    let Ok(mut stmt) = conn.prepare(sql) else {
        return Vec::new();
    };

    let Ok(rows) = stmt.query_map([], |row| {
        let word: String = row.get(0)?;
        let raw_translation: String = row.get(1)?;
        let collins = read_i32_lenient(row, 2);
        let oxford = read_i32_lenient(row, 3) == 1;
        let tag: String = row.get(4)?;
        let bnc = read_i32_lenient(row, 5);
        let frq = read_i32_lenient(row, 6);
        let exchange: String = row.get(7)?;
        let translation = unescape_newlines(&raw_translation);
        let base_score = compute_reverse_base_score(&word, oxford, collins, &tag, bnc, frq, &exchange);
        Ok(ReverseIndexEntry {
            word,
            translation,
            base_score,
        })
    }) else {
        return Vec::new();
    };

    let mut out = Vec::new();
    for item in rows.flatten() {
        out.push(item);
    }
    out
}

fn compute_reverse_base_score(
    word: &str,
    oxford: bool,
    collins: i32,
    raw_tag: &str,
    bnc: i32,
    frq: i32,
    exchange: &str,
) -> i32 {
    let mut score = 0i32;
    if oxford {
        score += 260;
    }
    if collins > 0 {
        score += collins.clamp(1, 5) * 45;
    }
    let tag_lower = raw_tag.to_ascii_lowercase();
    if tag_lower.contains("zk") || tag_lower.contains("gk") || tag_lower.contains("cet4") {
        score += 80;
    } else if tag_lower.contains("cet6")
        || tag_lower.contains("ky")
        || tag_lower.contains("ielts")
        || tag_lower.contains("toefl")
    {
        score += 40;
    }

    let rank = if frq > 0 { frq } else { bnc };
    if (1..=1000).contains(&rank) {
        score += 220;
    } else if (1001..=3000).contains(&rank) {
        score += 170;
    } else if (3001..=8000).contains(&rank) {
        score += 110;
    } else if (8001..=25000).contains(&rank) {
        score += 50;
    }

    // Penalize inflected entries (exchange points back to base lemma `0:...`) so lemmas rank first
    if exchange.split('/').any(|part| part.starts_with("0:")) {
        score -= 180;
    }

    if word.contains(' ') && word.len() > 20 {
        score -= 40;
    }

    score
}

fn score_chinese_translation(translation: &str, query: &str) -> Option<i32> {
    let q_chars = query.chars().count();
    let mut best: Option<i32> = None;
    let mut sense_idx = 0usize;

    for raw_line in translation.lines() {
        let stripped_line = strip_pos_and_domain_prefix(raw_line.trim());
        if stripped_line.is_empty() {
            continue;
        }
        for raw_sense in stripped_line.split([',', '，', ';', '；', '、', '/']) {
            let trimmed = raw_sense.trim();
            if trimmed.is_empty() {
                continue;
            }
            let core = strip_parenthetical_notes(trimmed);
            let candidate = if core.is_empty() { trimmed } else { core.as_str() };
            if candidate.contains(query) {
                let first_sense_bonus = if sense_idx == 0 {
                    120
                } else if sense_idx == 1 {
                    50
                } else {
                    0
                };
                let c_chars = candidate.chars().count();
                let extra = c_chars.saturating_sub(q_chars).min(12) as i32;

                let match_score = if candidate == query {
                    1000 + first_sense_bonus
                } else if candidate == format!("{}的", query)
                    || candidate == format!("{}地", query)
                    || candidate == format!("{}性", query)
                    || candidate == format!("使{}", query)
                {
                    860 + first_sense_bonus
                } else if candidate.starts_with(query) {
                    560 + first_sense_bonus - extra * 24
                } else {
                    let mut s = 220 + first_sense_bonus - extra * 18;
                    if let Some(byte_idx) = candidate.find(query) {
                        if let Some(prev_ch) = candidate[..byte_idx].chars().next_back() {
                            if matches!(prev_ch, '不' | '未' | '非' | '无' | '反' | '免' | '被') {
                                s -= 260;
                            }
                        }
                    }
                    s
                };

                best = Some(match best {
                    Some(prev) => prev.max(match_score),
                    None => match_score,
                });
            }
            sense_idx += 1;
        }
    }

    best
}

fn strip_pos_and_domain_prefix(mut line: &str) -> &str {
    loop {
        let trimmed = line.trim_start();
        // Strip leading POS like `vt.`, `n.`, `adj.`, `vi.`, `adv.`, `prep.`, `conj.`
        if let Some(dot_idx) = trimmed.find('.') {
            if dot_idx > 0
                && dot_idx <= 5
                && trimmed[..dot_idx].chars().all(|c| c.is_ascii_alphabetic())
            {
                line = trimmed[dot_idx + 1..].trim_start();
                continue;
            }
        }
        // Strip domain tags like `[计]`, `[医]`, `[法]`
        if trimmed.starts_with('[') {
            if let Some(close) = trimmed.find(']') {
                if close <= 16 {
                    line = trimmed[close + 1..].trim_start();
                    continue;
                }
            }
        }
        return trimmed;
    }
}

fn strip_parenthetical_notes(sense: &str) -> String {
    let mut out = String::with_capacity(sense.len());
    let mut depth = 0usize;
    for ch in sense.chars() {
        match ch {
            '(' | '（' => depth += 1,
            ')' | '）' => depth = depth.saturating_sub(1),
            _ if depth == 0 => out.push(ch),
            _ => {}
        }
    }
    out.trim().to_string()
}

fn escape_like_pattern(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len() + 2);
    out.push('%');
    for ch in raw.chars() {
        if matches!(ch, '%' | '_' | '\\') {
            out.push('\\');
        }
        out.push(ch);
    }
    out.push('%');
    out
}

fn query_reverse_fallback_sqlite(conn: &Connection, query: &str, limit: usize) -> Vec<String> {
    let pattern = escape_like_pattern(query);
    let Ok(mut stmt) = conn.prepare_cached(
        "SELECT word, COALESCE(translation, ''), COALESCE(collins, 0), COALESCE(oxford, 0), \
         COALESCE(tag, ''), COALESCE(bnc, 0), COALESCE(frq, 0), COALESCE(exchange, '') \
         FROM stardict \
         WHERE translation LIKE ?1 ESCAPE '\\' \
         LIMIT 64",
    ) else {
        return Vec::new();
    };

    let Ok(rows) = stmt.query_map([pattern], |row| {
        let word: String = row.get(0)?;
        let translation = unescape_newlines(&row.get::<_, String>(1)?);
        let collins = read_i32_lenient(row, 2);
        let oxford = read_i32_lenient(row, 3) == 1;
        let tag: String = row.get(4)?;
        let bnc = read_i32_lenient(row, 5);
        let frq = read_i32_lenient(row, 6);
        let exchange: String = row.get(7)?;
        let base = compute_reverse_base_score(&word, oxford, collins, &tag, bnc, frq, &exchange);
        Ok((word, translation, base))
    }) else {
        return Vec::new();
    };

    let mut scored: Vec<(i32, Reverse<usize>, String)> = Vec::new();
    for (word, translation, base) in rows.flatten() {
        if let Some(ms) = score_chinese_translation(&translation, query) {
            scored.push((ms + base, Reverse(word.len()), word));
        }
    }
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| b.1.cmp(&a.1)).then_with(|| a.2.cmp(&b.2)));
    scored.into_iter().take(limit).map(|(_, _, w)| w).collect()
}

fn is_cjk_ideograph(c: char) -> bool {
    ('\u{4E00}'..='\u{9FFF}').contains(&c)
        || ('\u{3400}'..='\u{4DBF}').contains(&c)
        || ('\u{F900}'..='\u{FAFF}').contains(&c)
}

fn normalize_chinese_query(raw: &str) -> String {
    raw.trim()
        .trim_matches(|c: char| {
            matches!(
                c,
                '“' | '”'
                    | '‘'
                    | '’'
                    | '"'
                    | '\''
                    | '('
                    | ')'
                    | '（'
                    | '）'
                    | '['
                    | ']'
                    | '【'
                    | '】'
                    | '《'
                    | '》'
                    | '.'
                    | '。'
                    | ','
                    | '，'
                    | '、'
                    | ';'
                    | '；'
                    | ':'
                    | '：'
                    | '!'
                    | '！'
                    | '?'
                    | '？'
            )
        })
        .trim()
        .to_string()
}

fn normalize_word_query(raw: &str) -> String {
    let trimmed = raw
        .trim()
        .trim_matches(|c: char| !c.is_alphanumeric() && c != '\'' && c != '-');
    trimmed
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn read_i32_lenient(row: &rusqlite::Row<'_>, idx: usize) -> i32 {
    if let Ok(v) = row.get::<_, i32>(idx) {
        return v;
    }
    if let Ok(s) = row.get::<_, String>(idx) {
        return s.trim().parse::<i32>().unwrap_or(0);
    }
    0
}

fn query_exact(conn: &Connection, word: &str) -> Option<DictionaryEntry> {
    let mut stmt = conn
        .prepare_cached(
            "SELECT word, COALESCE(phonetic, ''), COALESCE(definition, ''), \
             COALESCE(translation, ''), COALESCE(pos, ''), COALESCE(collins, 0), \
             COALESCE(oxford, 0), COALESCE(tag, ''), COALESCE(bnc, 0), \
             COALESCE(frq, 0), COALESCE(exchange, '') \
             FROM stardict WHERE word = ?1 COLLATE NOCASE LIMIT 1",
        )
        .ok()?;

    stmt.query_row([word], |row| {
        let word: String = row.get(0)?;
        let phonetic: String = row.get(1)?;
        let definition: String = row.get(2)?;
        let translation: String = row.get(3)?;
        let pos: String = row.get(4)?;
        let collins = read_i32_lenient(row, 5);
        let oxford_int = read_i32_lenient(row, 6);
        let raw_tag: String = row.get(7)?;
        let bnc = read_i32_lenient(row, 8);
        let frq = read_i32_lenient(row, 9);
        let exchange: String = row.get(10)?;

        let oxford = oxford_int == 1;
        let tags = format_tags(oxford, collins, &raw_tag, bnc, frq);
        let concise_translation = extract_concise_translation(&translation);
        let exchange_summary = parse_exchange(&exchange).summary;

        Ok(DictionaryEntry {
            word,
            phonetic,
            definition: unescape_newlines(&definition),
            translation: unescape_newlines(&translation),
            concise_translation,
            pos,
            collins,
            oxford,
            tags,
            bnc,
            frq,
            exchange,
            exchange_summary,
        })
    })
    .optional()
    .ok()
    .flatten()
}

fn unescape_newlines(s: &str) -> String {
    s.replace("\\n", "\n").replace("\r\n", "\n")
}

fn extract_concise_translation(raw: &str) -> Vec<String> {
    let normalized = unescape_newlines(raw);
    normalized
        .lines()
        .map(|l| l.trim())
        .filter(|l| !l.is_empty())
        .take(5)
        .map(|l| l.to_string())
        .collect()
}

fn format_tags(oxford: bool, collins: i32, raw_tag: &str, bnc: i32, frq: i32) -> Vec<String> {
    let mut tags = Vec::new();
    if oxford {
        tags.push("牛津3000".to_string());
    }
    if collins > 0 {
        let stars = "★".repeat(collins.clamp(1, 5) as usize);
        tags.push(format!("柯林斯 {}", stars));
    }
    for token in raw_tag.split_whitespace() {
        let mapped = match token.to_ascii_lowercase().as_str() {
            "zk" => Some("中考"),
            "gk" => Some("高考"),
            "cet4" => Some("CET4"),
            "cet6" => Some("CET6"),
            "ky" => Some("考研"),
            "toefl" => Some("TOEFL"),
            "ielts" => Some("IELTS"),
            "gre" => Some("GRE"),
            _ => None,
        };
        if let Some(label) = mapped {
            if !tags.iter().any(|t| t == label) {
                tags.push(label.to_string());
            }
        }
    }
    let rank = if frq > 0 { frq } else { bnc };
    if rank > 0 {
        tags.push(format!("词频 #{}", rank));
    }
    tags
}

#[cfg(test)]
mod tests {
    use super::*;

    fn create_test_db(path: &Path) {
        let conn = Connection::open(path).unwrap();
        conn.execute_batch(
            "CREATE TABLE stardict (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                word VARCHAR(64) NOT NULL UNIQUE COLLATE NOCASE,
                sw VARCHAR(64) NOT NULL,
                phonetic VARCHAR(64),
                definition TEXT,
                translation TEXT,
                pos VARCHAR(16),
                collins INTEGER DEFAULT 0,
                oxford INTEGER DEFAULT 0,
                tag VARCHAR(64),
                bnc INTEGER DEFAULT 0,
                frq INTEGER DEFAULT 0,
                exchange TEXT,
                detail TEXT,
                audio TEXT
            );
            INSERT INTO stardict (word, sw, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange) VALUES
            ('adopt', 'adopt', 'əˈdɒpt', 'v. take up or start to use or follow', 'vt. 采纳, 选用, 收养\\nvi. 过继', 'v:100', 4, 1, 'gk cet4 cet6 ky toefl ielts', 1420, 1380, 'p:adopted/d:adopted/i:adopting/3:adopts'),
            ('adopted', 'adopted', 'əˈdɒptɪd', 'adj. legally taken and brought up', 'adj. 被收养的, 被采纳的\\nv. 采纳(adopt的过去式和过去分词)', 'j:60/v:40', 2, 0, 'cet4', 4200, 4100, '0:adopt/1:pd'),
            ('efficient', 'efficient', 'ɪˈfɪʃnt', 'adj. achieving maximum productivity with minimum wasted effort', 'adj. 高效的, 省电省力的, 有能力的', 'j:100', 3, 1, 'gk cet4 cet6 ielts', 2100, 1950, 'r:more efficient/t:most efficient');",
        )
        .unwrap();
    }

    #[test]
    fn lookup_exact_exchange_and_lemmatized_under_5ms() {
        let dir = std::env::temp_dir().join(format!("lexisnap_ecdict_test_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let db_path = dir.join("test_ecdict.sqlite");
        let _ = std::fs::remove_file(&db_path);
        create_test_db(&db_path);

        let repo = EcdictRepository::open(&db_path).unwrap();

        // Exact match
        let r1 = repo.lookup("Adopt").expect("should find adopt");
        assert_eq!(r1.matched_word, "adopt");
        assert!(r1.entry.oxford);
        assert!(r1.entry.tags.contains(&"牛津3000".to_string()));
        assert!(r1.elapsed_micros < 5_000, "lookup took {}us", r1.elapsed_micros);

        // Exchange 0:lemma resolution
        let r2 = repo.lookup("adopted").expect("should find adopted");
        assert_eq!(r2.matched_word, "adopted");
        assert_eq!(r2.lemma.as_deref(), Some("adopt"));
        assert_eq!(r2.base_entry.as_ref().unwrap().word, "adopt");

        // Lemmatizer fallback (efficiently not in DB -> resolves to efficient)
        let r3 = repo.lookup("efficiently").expect("should lemmatize efficiently");
        assert_eq!(r3.matched_word, "efficient");
        assert_eq!(r3.lemma.as_deref(), Some("efficient"));

        // Non-ASCII query must not panic
        assert!(repo.lookup("一一ing").is_none());

        // Cached status count matches
        let status = repo.status();
        assert_eq!(status.entry_count, 3);
        assert!(status.is_sample);

        // Reverse Chinese -> English lookup ranks base word above inflected form
        let zh1 = repo
            .lookup_reverse_chinese("采纳", 5)
            .expect("should reverse-match 采纳");
        assert_eq!(zh1.entries[0].word, "adopt");

        // Modifier-suffix Chinese query ("高效" matches "高效的")
        let zh2 = repo
            .lookup_reverse_chinese("高效", 5)
            .expect("should reverse-match 高效");
        assert_eq!(zh2.entries[0].word, "efficient");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn tolerates_empty_string_typed_integer_columns() {
        let dir = std::env::temp_dir().join(format!("lexisnap_ecdict_strint_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let db_path = dir.join("strint.sqlite");
        let _ = std::fs::remove_file(&db_path);

        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE stardict (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                word VARCHAR(64) NOT NULL UNIQUE COLLATE NOCASE,
                sw VARCHAR(64) NOT NULL,
                phonetic VARCHAR(64),
                definition TEXT,
                translation TEXT,
                pos VARCHAR(16),
                collins INTEGER DEFAULT 0,
                oxford INTEGER DEFAULT 0,
                tag VARCHAR(64),
                bnc INTEGER DEFAULT 0,
                frq INTEGER DEFAULT 0,
                exchange TEXT
            );
            INSERT INTO stardict (word, sw, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange) VALUES
            ('deal with', 'dealwith', 'diːl wɪð', 'v. handle', 'v. 处理', 'v:100', '', '', '', '', '', '');",
        )
        .unwrap();
        drop(conn);

        let repo = EcdictRepository::open(&db_path).unwrap();
        let res = repo.lookup("dealing with").expect("should match phrase via leading-verb lemmatization");
        assert_eq!(res.matched_word, "deal with");
        assert_eq!(res.entry.collins, 0);
        assert!(!res.entry.oxford);
        assert_eq!(res.entry.bnc, 0);
        assert_eq!(res.entry.frq, 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejects_invalid_sqlite_without_stardict_schema() {
        let dir = std::env::temp_dir().join(format!("lexisnap_ecdict_invalid_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&dir);
        let db_path = dir.join("other.sqlite");
        let _ = std::fs::remove_file(&db_path);

        let conn = Connection::open(&db_path).unwrap();
        conn.execute_batch("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);")
            .unwrap();
        drop(conn);

        assert!(EcdictRepository::open(&db_path).is_err());

        // Also reject stardict table missing required columns
        let bad_cols = dir.join("bad_cols.sqlite");
        let conn2 = Connection::open(&bad_cols).unwrap();
        conn2
            .execute_batch("CREATE TABLE stardict (word TEXT);")
            .unwrap();
        drop(conn2);
        assert!(EcdictRepository::open(&bad_cols).is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
