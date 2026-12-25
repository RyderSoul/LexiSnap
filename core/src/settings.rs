use std::fs;
#[cfg(not(unix))]
use std::fs::File;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::models::AppSettings;

static TMP_SEQ: AtomicU64 = AtomicU64::new(0);

pub struct SettingsStore {
    path: PathBuf,
}

impl SettingsStore {
    pub fn new<P: AsRef<Path>>(data_dir: P) -> Self {
        Self {
            path: data_dir.as_ref().join("settings.json"),
        }
    }

    pub fn load(&self) -> AppSettings {
        let Ok(content) = fs::read_to_string(&self.path) else {
            return AppSettings::default();
        };
        serde_json::from_str::<AppSettings>(&content).unwrap_or_default()
    }

    pub fn save(&self, settings: &AppSettings) -> Result<(), String> {
        let parent = self.path.parent().unwrap_or_else(|| Path::new("."));
        fs::create_dir_all(parent).map_err(|e| format!("Failed to create settings dir: {}", e))?;

        let json = serde_json::to_string_pretty(settings)
            .map_err(|e| format!("Failed to serialize settings: {}", e))?;

        let seq = TMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp = parent.join(format!(
            ".settings_{}_{}.json.tmp",
            std::process::id(),
            seq
        ));

        let write_result = (|| -> std::io::Result<()> {
            let mut file = {
                #[cfg(unix)]
                {
                    use std::os::unix::fs::OpenOptionsExt;
                    fs::OpenOptions::new()
                        .write(true)
                        .create_new(true)
                        .mode(0o600)
                        .open(&tmp)?
                }
                #[cfg(not(unix))]
                {
                    File::create(&tmp)?
                }
            };
            file.write_all(json.as_bytes())?;
            file.sync_all()?;
            Ok(())
        })();

        if let Err(e) = write_result {
            let _ = fs::remove_file(&tmp);
            return Err(format!("Failed to write temp settings: {}", e));
        }

        if let Err(e) = fs::rename(&tmp, &self.path) {
            let _ = fs::remove_file(&tmp);
            return Err(format!("Failed to save settings: {}", e));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrips_settings_json() {
        let dir = std::env::temp_dir().join(format!("lexisnap_settings_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let store = SettingsStore::new(&dir);

        let default_loaded = store.load();
        assert_eq!(default_loaded.model, "gpt-4o-mini");

        let mut custom = default_loaded;
        custom.api_base_url = "https://proxy.local/v1".to_string();
        custom.api_key = "sk-abc".to_string();
        custom.model = "deepseek-chat".to_string();
        custom.auto_stream_ai_for_words = false;
        store.save(&custom).unwrap();

        let reloaded = store.load();
        assert_eq!(reloaded, custom);

        let _ = fs::remove_dir_all(&dir);
    }
}
