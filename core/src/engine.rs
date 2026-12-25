use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::Instant;

use crate::ai::build_ai_request;
use crate::ecdict::EcdictRepository;
use crate::history::LookupHistoryStore;
use crate::lemmatizer::candidate_lemmas;
use crate::models::{
    AIMode, AIRequestSpec, AddInboxResult, AppSettings, DictionaryStatus, LocalLookupResponse,
    LookupHistoryEntry, RouteKind, VocabMatch, VocabSummary,
};
use crate::router::route_query;
use crate::settings::SettingsStore;
use crate::vocab::VocabService;

pub struct LexiSnapEngine {
    data_dir: PathBuf,
    bundled_sample_db: Option<PathBuf>,
    settings_store: SettingsStore,
    settings: Mutex<AppSettings>,
    ecdict: Mutex<Option<EcdictRepository>>,
    vocab: VocabService,
    history: LookupHistoryStore,
}

impl LexiSnapEngine {
    pub fn new<P: AsRef<Path>>(data_dir: P, bundled_sample_db: Option<PathBuf>) -> Self {
        let data_dir = data_dir.as_ref().to_path_buf();
        let settings_store = SettingsStore::new(&data_dir);
        let settings = settings_store.load();

        let vocab = VocabService::new(&settings.vocab_file_path);
        let history = LookupHistoryStore::open(&data_dir);
        let repo = Self::resolve_ecdict(&settings.ecdict_db_path, &data_dir, bundled_sample_db.as_deref());

        Self {
            data_dir,
            bundled_sample_db,
            settings_store,
            settings: Mutex::new(settings),
            ecdict: Mutex::new(repo),
            vocab,
            history,
        }
    }

    fn resolve_ecdict(
        configured_path: &str,
        data_dir: &Path,
        bundled_sample: Option<&Path>,
    ) -> Option<EcdictRepository> {
        let mut candidates: Vec<PathBuf> = Vec::new();
        if !configured_path.trim().is_empty() {
            candidates.push(PathBuf::from(configured_path.trim()));
        }
        // Standard user-imported full ECDICT locations
        candidates.push(data_dir.join("stardict.db"));
        candidates.push(data_dir.join("ecdict.sqlite"));
        // Bundled starter DB fallback
        if let Some(sample) = bundled_sample {
            candidates.push(sample.to_path_buf());
        }

        for path in candidates {
            if path.exists() {
                if let Ok(repo) = EcdictRepository::open(&path) {
                    return Some(repo);
                }
            }
        }
        None
    }

    pub fn get_settings(&self) -> AppSettings {
        self.settings
            .lock()
            .map(|g| g.clone())
            .unwrap_or_default()
    }

    pub fn save_settings(&self, new_settings: AppSettings) -> Result<(), String> {
        let mut settings_guard = self
            .settings
            .lock()
            .map_err(|_| "Settings lock poisoned".to_string())?;
        let ecdict_path_changed = settings_guard.ecdict_db_path != new_settings.ecdict_db_path;
        let vocab_path_changed = settings_guard.vocab_file_path != new_settings.vocab_file_path;

        self.settings_store.save(&new_settings)?;
        if vocab_path_changed {
            self.vocab.set_path(&new_settings.vocab_file_path);
        }

        if ecdict_path_changed {
            let new_repo = Self::resolve_ecdict(
                &new_settings.ecdict_db_path,
                &self.data_dir,
                self.bundled_sample_db.as_deref(),
            );
            if let Ok(mut guard) = self.ecdict.lock() {
                *guard = new_repo;
            }
        }
        *settings_guard = new_settings;
        Ok(())
    }

    pub fn dictionary_status(&self) -> DictionaryStatus {
        let Ok(guard) = self.ecdict.lock() else {
            return DictionaryStatus {
                available: false,
                path: String::new(),
                entry_count: 0,
                is_sample: true,
            };
        };
        match guard.as_ref() {
            Some(repo) => repo.status(),
            None => DictionaryStatus {
                available: false,
                path: String::new(),
                entry_count: 0,
                is_sample: true,
            },
        }
    }

    pub fn vocab_summary(&self) -> VocabSummary {
        self.vocab.summary()
    }

    pub fn top_history(&self, limit: usize) -> Vec<LookupHistoryEntry> {
        self.history.top_entries(limit)
    }

    /// Executes the instant local phase: routing + ECDICT SQLite + VOCAB.md + history count.
    pub fn lookup_local(&self, raw_query: &str, source_app: Option<String>) -> LocalLookupResponse {
        let started = Instant::now();
        let route = route_query(raw_query);

        let mut dictionary = None;
        let mut reverse_dictionary = None;
        let mut dictionary_available = false;
        let mut vocab = VocabMatch::default();
        let mut lookup_count = 0;

        if route.kind == RouteKind::LocalThenAi && !route.normalized_query.is_empty() {
            if route.is_chinese {
                if let Ok(guard) = self.ecdict.lock() {
                    if let Some(repo) = guard.as_ref() {
                        dictionary_available = true;
                        reverse_dictionary = repo.lookup_reverse_chinese(&route.normalized_query, 6);
                    }
                }

                // Cross-link top matched English candidates with VOCAB.md so personal reminders show up
                let mut vocab_candidates: Vec<String> = Vec::new();
                if let Some(ref rev) = reverse_dictionary {
                    for entry in rev.entries.iter().take(3) {
                        vocab_candidates.push(entry.word.clone());
                    }
                }
                vocab_candidates.push(route.normalized_query.clone());
                vocab = self.vocab.lookup(&vocab_candidates);

                lookup_count = self.history.record(&route.normalized_query);
            } else {
                if let Ok(guard) = self.ecdict.lock() {
                    if let Some(repo) = guard.as_ref() {
                        dictionary_available = true;
                        dictionary = repo.lookup(&route.normalized_query);
                    }
                }

                // Collect candidate forms for VOCAB.md matching (raw + matched + lemma + heuristic lemmas)
                let mut vocab_candidates = vec![route.normalized_query.clone()];
                if let Some(ref dict) = dictionary {
                    if !vocab_candidates
                        .iter()
                        .any(|c| c.eq_ignore_ascii_case(&dict.matched_word))
                    {
                        vocab_candidates.push(dict.matched_word.clone());
                    }
                    if let Some(ref lemma) = dict.lemma {
                        if !vocab_candidates
                            .iter()
                            .any(|c| c.eq_ignore_ascii_case(lemma))
                        {
                            vocab_candidates.push(lemma.clone());
                        }
                    }
                }
                for cand in candidate_lemmas(&route.normalized_query) {
                    if !vocab_candidates
                        .iter()
                        .any(|c| c.eq_ignore_ascii_case(&cand))
                    {
                        vocab_candidates.push(cand);
                    }
                }

                vocab = self.vocab.lookup(&vocab_candidates);

                // Track lookup frequency under canonical lemma if available, else matched_word, else normalized query
                let canonical_key = dictionary
                    .as_ref()
                    .and_then(|d| d.lemma.as_deref().or(Some(d.matched_word.as_str())))
                    .unwrap_or(&route.normalized_query);
                lookup_count = self.history.record(canonical_key);
            }
        } else {
            if let Ok(guard) = self.ecdict.lock() {
                dictionary_available = guard.is_some();
            }
            vocab.vocab_file_available = self.vocab.summary().available;
        }

        LocalLookupResponse {
            query: route.normalized_query.clone(),
            route,
            dictionary,
            reverse_dictionary,
            vocab,
            lookup_count,
            source_app,
            elapsed_micros: started.elapsed().as_micros() as u64,
            dictionary_available,
        }
    }

    pub fn add_to_vocab_inbox(
        &self,
        date_override: Option<&str>,
        source: &str,
        term: &str,
        meaning: &str,
    ) -> AddInboxResult {
        self.vocab.add_to_inbox(date_override, source, term, meaning)
    }

    pub fn build_ai_request(
        &self,
        query: &str,
        mode: AIMode,
        context_hint: Option<&str>,
    ) -> Result<AIRequestSpec, String> {
        let settings = self.get_settings();
        self.build_ai_request_with_settings(&settings, query, mode, context_hint)
    }

    pub fn build_ai_request_with_settings(
        &self,
        settings: &AppSettings,
        query: &str,
        mode: AIMode,
        context_hint: Option<&str>,
    ) -> Result<AIRequestSpec, String> {
        let route = route_query(query);
        build_ai_request(settings, query, mode, context_hint, route.is_chinese)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::Connection;
    use std::sync::Arc;

    #[test]
    fn matches_vocab_for_adverb_even_when_dict_entry_has_empty_exchange() {
        let dir = std::env::temp_dir().join(format!("lexisnap_engine_adv_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let db_path = dir.join("stardict.db");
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
            ('efficiently', 'efficiently', '', 'adv. in an efficient manner', 'adv. 高效地', 'r:100', 0, 0, '', 0, 0, ''),
            ('adopt', 'adopt', '', 'v. take up', 'v. 采纳', 'v:100', 4, 1, 'cet4', 1000, 1000, '');",
        )
        .unwrap();
        drop(conn);

        let vocab_path = dir.join("VOCAB.md");
        std::fs::write(
            &vocab_path,
            "## 形近词排雷对照表\n| 容易看混的词 | 真实意思 | 你容易串成的词 | 一句话区分 | 状态 |\n| --- | --- | --- | --- | --- |\n| `efficient` | 高效的 | `effective` | 省电快 | 排雷中 |\n",
        )
        .unwrap();

        let engine = LexiSnapEngine::new(&dir, None);
        let mut settings = engine.get_settings();
        settings.vocab_file_path = vocab_path.to_string_lossy().to_string();
        engine.save_settings(settings).unwrap();

        let resp = engine.lookup_local("efficiently", Some("Safari".to_string()));
        assert_eq!(resp.dictionary.as_ref().unwrap().matched_word, "efficiently");
        assert_eq!(resp.vocab.confusable.as_ref().unwrap().word, "efficient");

        // Quoted word history key falls back to matched_word ("adopt")
        let r_quoted = engine.lookup_local("“adopt”", None);
        assert_eq!(r_quoted.lookup_count, 1);
        let top = engine.top_history(5);
        assert!(top.iter().any(|h| h.term == "adopt" && h.count == 1));

        // Concurrent save_settings must stay serialized without error
        let engine_arc = Arc::new(engine);
        let mut threads = Vec::new();
        for i in 0..6 {
            let e = Arc::clone(&engine_arc);
            threads.push(std::thread::spawn(move || {
                let mut s = e.get_settings();
                s.model = format!("model-{}", i);
                e.save_settings(s).unwrap();
            }));
        }
        for t in threads {
            t.join().unwrap();
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}
