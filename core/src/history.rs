use std::collections::HashMap;
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

use chrono::Local;
use serde::{Deserialize, Serialize};

use crate::models::LookupHistoryEntry;

static HISTORY_TMP_SEQ: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Default, Serialize, Deserialize)]
struct HistoryFile {
    counts: HashMap<String, LookupHistoryEntry>,
}

pub struct LookupHistoryStore {
    path: PathBuf,
    state: Mutex<HistoryFile>,
}

impl LookupHistoryStore {
    pub fn open<P: AsRef<Path>>(data_dir: P) -> Self {
        let path = data_dir.as_ref().join("lookup_history.json");
        let state = fs::read_to_string(&path)
            .ok()
            .and_then(|s| serde_json::from_str::<HistoryFile>(&s).ok())
            .unwrap_or_default();

        Self {
            path,
            state: Mutex::new(state),
        }
    }

    pub fn record(&self, raw_term: &str) -> u32 {
        let key = raw_term.trim().to_ascii_lowercase();
        if key.is_empty() {
            return 0;
        }
        let now = Local::now().format("%Y-%m-%d %H:%M:%S").to_string();
        let Ok(mut guard) = self.state.lock() else {
            return 0;
        };

        let entry = guard
            .counts
            .entry(key.clone())
            .or_insert_with(|| LookupHistoryEntry {
                term: key,
                count: 0,
                last_looked_up: String::new(),
            });
        entry.count = entry.count.saturating_add(1);
        entry.last_looked_up = now;
        let new_count = entry.count;

        let _ = self.persist_locked(&guard);
        new_count
    }

    pub fn get_count(&self, raw_term: &str) -> u32 {
        let key = raw_term.trim().to_ascii_lowercase();
        self.state
            .lock()
            .ok()
            .and_then(|g| g.counts.get(&key).map(|e| e.count))
            .unwrap_or(0)
    }

    pub fn top_entries(&self, limit: usize) -> Vec<LookupHistoryEntry> {
        let Ok(guard) = self.state.lock() else {
            return Vec::new();
        };
        let mut items: Vec<LookupHistoryEntry> = guard.counts.values().cloned().collect();
        items.sort_by(|a, b| {
            b.count
                .cmp(&a.count)
                .then_with(|| b.last_looked_up.cmp(&a.last_looked_up))
        });
        items.truncate(limit);
        items
    }

    fn persist_locked(&self, state: &HistoryFile) -> Result<(), String> {
        let parent = self.path.parent().unwrap_or_else(|| Path::new("."));
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        let json = serde_json::to_string_pretty(state).map_err(|e| e.to_string())?;
        let seq = HISTORY_TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp = parent.join(format!(
            ".lookup_history_{}_{}.json.tmp",
            std::process::id(),
            seq
        ));

        let write_result = (|| -> std::io::Result<()> {
            let mut file = File::create(&tmp)?;
            file.write_all(json.as_bytes())?;
            Ok(())
        })();

        if let Err(e) = write_result {
            let _ = fs::remove_file(&tmp);
            return Err(e.to_string());
        }
        if let Err(e) = fs::rename(&tmp, &self.path) {
            let _ = fs::remove_file(&tmp);
            return Err(e.to_string());
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tracks_and_persists_lookup_counts() {
        let dir = std::env::temp_dir().join(format!("lexisnap_history_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);

        {
            let store = LookupHistoryStore::open(&dir);
            assert_eq!(store.record("adopt"), 1);
            assert_eq!(store.record("Adopt"), 2);
            assert_eq!(store.record("efficient"), 1);
        }

        let reopened = LookupHistoryStore::open(&dir);
        assert_eq!(reopened.get_count("adopt"), 2);
        let top = reopened.top_entries(5);
        assert_eq!(top[0].term, "adopt");
        assert_eq!(top[0].count, 2);

        let _ = fs::remove_dir_all(&dir);
    }
}
