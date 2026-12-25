use std::env;
use std::path::PathBuf;

use lexisnap_core::engine::LexiSnapEngine;
use lexisnap_core::models::default_data_dir;

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() || args[0] == "-h" || args[0] == "--help" {
        eprintln!("Usage:");
        eprintln!("  lexisnap-cli lookup <text>");
        eprintln!("  lexisnap-cli vocab-summary");
        eprintln!("  lexisnap-cli dict-status");
        return;
    }

    let data_dir = env::var("LEXISNAP_DATA_DIR")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .map(PathBuf::from)
        .unwrap_or_else(default_data_dir);

    let sample_db = env::current_dir()
        .ok()
        .map(|d| d.join("Resources/sample_ecdict.sqlite"))
        .filter(|p| p.exists());

    let engine = LexiSnapEngine::new(data_dir, sample_db);

    match args[0].as_str() {
        "lookup" => {
            let query = args[1..].join(" ");
            let resp = engine.lookup_local(&query, Some("CLI".to_string()));
            println!("{}", serde_json::to_string_pretty(&resp).unwrap());
        }
        "vocab-summary" => {
            let summary = engine.vocab_summary();
            println!("{}", serde_json::to_string_pretty(&summary).unwrap());
        }
        "dict-status" => {
            let status = engine.dictionary_status();
            println!("{}", serde_json::to_string_pretty(&status).unwrap());
        }
        other => {
            eprintln!("Unknown subcommand: {}", other);
            std::process::exit(1);
        }
    }
}
