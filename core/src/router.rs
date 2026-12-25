use crate::models::{AIMode, QueryRoute, RouteKind};

const OUTER_PUNCT: &[char] = &[
    '“', '”', '‘', '’', '"', '\'', '(', ')', '（', '）', '[', ']', '【', '】', '《', '》', '.',
    '。', ',', '，', '、', ';', '；', ':', '：', '!', '！', '?', '？',
];

/// Routes a raw user query into either:
/// - `RouteKind::LocalThenAi` (single English word / 2~3 word phrase, or 1~6 char Chinese word/term)
/// - `RouteKind::AiDirect` (long sentence, paragraph, code/error message, or longer Chinese text)
pub fn route_query(raw: &str) -> QueryRoute {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return QueryRoute {
            kind: RouteKind::LocalThenAi,
            default_ai_mode: AIMode::ExplainWordPlain,
            normalized_query: String::new(),
            is_chinese: false,
            word_count: 0,
        };
    }

    let is_multiline = trimmed.contains('\n') || trimmed.contains('\r');
    let normalized = if is_multiline {
        trimmed.replace("\r\n", "\n")
    } else {
        trimmed.split_whitespace().collect::<Vec<_>>().join(" ")
    };

    let is_chinese = contains_cjk(&normalized);
    let words: Vec<&str> = normalized.split_whitespace().collect();
    let word_count = words.len();

    // 1. Check 1-3 word English word/phrase (stripping outer punctuation & curly quotes)
    //    PRIOR to error heuristics so words like "exceptional", "adopted,", or "“adopt”"
    //    always route to LocalThenAi.
    if !is_multiline && !is_chinese {
        let stripped_outer = normalized
            .trim_matches(|c: char| OUTER_PUNCT.contains(&c))
            .trim();
        let stripped_words: Vec<&str> = stripped_outer.split_whitespace().collect();
        let stripped_word_count = stripped_words.len();

        let has_internal_sentence_punct = stripped_outer.contains('.')
            || stripped_outer.contains('?')
            || stripped_outer.contains('!')
            || stripped_outer.contains(';')
            || stripped_outer.contains(':')
            || stripped_outer.contains(',');

        let is_word_like = (1..=3).contains(&stripped_word_count)
            && stripped_outer.len() <= 40
            && !has_internal_sentence_punct
            && !is_explicit_error_identifier(stripped_outer)
            && stripped_words.iter().all(|w| is_english_word_token(w));

        if is_word_like {
            return QueryRoute {
                kind: RouteKind::LocalThenAi,
                default_ai_mode: AIMode::ExplainWordPlain,
                normalized_query: stripped_outer.to_string(),
                is_chinese: false,
                word_count: stripped_word_count,
            };
        }
    }

    // 2. Technical error / stack trace / code snippet -> direct AI error explanation
    if looks_like_error_or_code(&normalized) {
        return QueryRoute {
            kind: RouteKind::AiDirect,
            default_ai_mode: AIMode::ExplainError,
            normalized_query: normalized,
            is_chinese,
            word_count,
        };
    }

    // 3. Chinese text: short Chinese word/term (<= 6 chars, single line, no internal sentence punct)
    //    routes to LocalThenAi for instant offline reverse ECDICT + AI CN->EN dictionary breakdown;
    //    longer Chinese phrases/sentences route directly to AI translation (CN -> EN).
    if is_chinese {
        if !is_multiline {
            let stripped_zh = normalized
                .trim_matches(|c: char| OUTER_PUNCT.contains(&c))
                .trim();
            let has_internal_punct = stripped_zh.chars().any(|c| {
                matches!(
                    c,
                    '。' | '？' | '！' | '；' | '：' | '，' | ',' | '.' | '?' | '!' | ';' | ':'
                )
            });
            let char_count = stripped_zh.chars().count();
            let has_cjk = stripped_zh.chars().any(is_cjk_ideograph);

            if has_cjk && !has_internal_punct && (1..=6).contains(&char_count) {
                return QueryRoute {
                    kind: RouteKind::LocalThenAi,
                    default_ai_mode: AIMode::ExplainWordPlain,
                    normalized_query: stripped_zh.to_string(),
                    is_chinese: true,
                    word_count: 1,
                };
            }
        }

        return QueryRoute {
            kind: RouteKind::AiDirect,
            default_ai_mode: AIMode::Translate,
            normalized_query: normalized,
            is_chinese: true,
            word_count,
        };
    }

    // 4. Long sentence / paragraph -> direct AI translation
    QueryRoute {
        kind: RouteKind::AiDirect,
        default_ai_mode: AIMode::Translate,
        normalized_query: normalized,
        is_chinese: false,
        word_count,
    }
}

fn is_cjk_ideograph(c: char) -> bool {
    ('\u{4E00}'..='\u{9FFF}').contains(&c)
        || ('\u{3400}'..='\u{4DBF}').contains(&c)
        || ('\u{F900}'..='\u{FAFF}').contains(&c)
}

fn contains_cjk(s: &str) -> bool {
    let mut cjk_count = 0usize;
    let mut ascii_alpha_count = 0usize;
    for c in s.chars() {
        if is_cjk_ideograph(c) {
            cjk_count += 1;
        } else if c.is_ascii_alphabetic() {
            ascii_alpha_count += 1;
        }
    }
    if cjk_count == 0 {
        return false;
    }
    ascii_alpha_count == 0 || cjk_count * 8 >= ascii_alpha_count
}

fn is_english_word_token(token: &str) -> bool {
    let cleaned = token.trim_matches(|c: char| {
        matches!(
            c,
            '“' | '”' | '‘' | '’' | '"' | '\'' | '(' | ')' | '[' | ']'
        )
    });
    if cleaned.is_empty() {
        return false;
    }
    let has_alpha = cleaned.chars().any(|c| c.is_ascii_alphabetic());
    let all_allowed = cleaned
        .chars()
        .all(|c| c.is_ascii_alphabetic() || matches!(c, '-' | '\'' | '’'));
    has_alpha && all_allowed
}

fn is_explicit_error_identifier(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "nullpointerexception"
            | "illegalargumentexception"
            | "runtimeexception"
            | "indexoutofboundsexception"
            | "outofmemoryerror"
            | "stackoverflowerror"
            | "typeerror"
            | "syntaxerror"
            | "referenceerror"
            | "valueerror"
            | "keyerror"
            | "econnrefused"
            | "etimedout"
            | "enoent"
            | "eacces"
            | "segmentation fault"
            | "permission denied"
            | "connection refused"
            | "access denied"
            | "stack overflow"
            | "failed to compile"
            | "failed to connect"
            | "failed to fetch"
            | "failed to build"
            | "failed to parse"
            | "failed to load"
            | "cannot find module"
            | "cannot find symbol"
    )
}

fn looks_like_error_or_code(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();

    // Strong multi-signal error indicators (avoid bare prose words like "exception" / "cannot find ")
    let error_keywords = [
        "error:",
        "exception:",
        "exception in",
        "unhandled exception",
        "traceback",
        "stack trace",
        "panic:",
        "fatal:",
        "segmentation fault",
        "econnrefused",
        "etimedout",
        "permission denied",
        "nullpointerexception",
        "illegalargumentexception",
        "runtimeexception",
        "typeerror",
        "syntaxerror",
        "referenceerror",
        "status code",
        "exit code",
        "http 4",
        "http 5",
        "failed to compile",
        "failed to connect",
        "failed to fetch",
        "failed to load",
        "failed to parse",
        "failed to open",
        "failed to build",
        "failed to resolve",
        "failed to bind",
        "failed to start",
        "cannot find module",
        "cannot find symbol",
        "cannot find package",
        "cannot find file",
        "cannot find name",
        "undefined is not",
    ];
    if error_keywords.iter().any(|k| lower.contains(k)) {
        return true;
    }

    // Code/log structural signals (exclude `;` and `` ` `` so prose with semicolons or inline code terms stays prose)
    let code_symbols = text
        .chars()
        .filter(|c| matches!(c, '{' | '}' | '<' | '>' | '=' | '\\'))
        .count();
    if code_symbols >= 3 {
        return true;
    }

    if text.contains("::")
        || text.contains("=>")
        || (text.contains("->") && (text.contains('(') || text.contains('{') || text.contains('<')))
    {
        return true;
    }

    // Path + line number like foo/bar.swift:42 or main.rs:12
    if (text.contains('/') || text.contains('\\'))
        && (text.contains(".rs:")
            || text.contains(".swift:")
            || text.contains(".ts:")
            || text.contains(".js:")
            || text.contains(".py:")
            || text.contains(".go:"))
    {
        return true;
    }

    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn routes_single_word_and_short_phrase_to_local_then_ai() {
        let r1 = route_query("adopted");
        assert_eq!(r1.kind, RouteKind::LocalThenAi);
        assert_eq!(r1.default_ai_mode, AIMode::ExplainWordPlain);

        let r2 = route_query("battery life");
        assert_eq!(r2.kind, RouteKind::LocalThenAi);

        let r3 = route_query("make a decision");
        assert_eq!(r3.kind, RouteKind::LocalThenAi);
    }

    #[test]
    fn strips_outer_punctuation_and_curly_quotes_for_word_lookups() {
        let r1 = route_query("adopted,");
        assert_eq!(r1.kind, RouteKind::LocalThenAi);
        assert_eq!(r1.normalized_query, "adopted");

        let r2 = route_query("“adopt”");
        assert_eq!(r2.kind, RouteKind::LocalThenAi);
        assert_eq!(r2.normalized_query, "adopt");

        let r3 = route_query("‘check out’!");
        assert_eq!(r3.kind, RouteKind::LocalThenAi);
        assert_eq!(r3.normalized_query, "check out");

        let r4 = route_query("exceptional");
        assert_eq!(r4.kind, RouteKind::LocalThenAi);
        assert_eq!(r4.normalized_query, "exceptional");
    }

    #[test]
    fn does_not_misroute_prose_to_explain_error() {
        let r1 = route_query("I cannot find my passport anywhere in the hotel room.");
        assert_eq!(r1.kind, RouteKind::AiDirect);
        assert_eq!(r1.default_ai_mode, AIMode::Translate);

        let r2 = route_query("First, plan carefully; second, execute cleanly; third, review; fourth, ship.");
        assert_eq!(r2.kind, RouteKind::AiDirect);
        assert_eq!(r2.default_ai_mode, AIMode::Translate);

        let r3 = route_query("Compare `adopt` and `adapt` in this architecture document.");
        assert_eq!(r3.kind, RouteKind::AiDirect);
        assert_eq!(r3.default_ai_mode, AIMode::Translate);
    }

    #[test]
    fn excludes_cjk_punctuation_from_contains_cjk() {
        // Fullwidth space U+3000 must not trigger Chinese routing
        let r = route_query("adopt\u{3000}");
        assert!(!r.is_chinese);
        assert_eq!(r.kind, RouteKind::LocalThenAi);
        assert_eq!(r.normalized_query, "adopt");
    }

    #[test]
    fn routes_sentence_and_paragraph_to_ai_direct() {
        let r = route_query("We decided to adopt the new architecture because it is significantly more efficient.");
        assert_eq!(r.kind, RouteKind::AiDirect);
        assert_eq!(r.default_ai_mode, AIMode::Translate);
    }

    #[test]
    fn routes_technical_error_to_explain_error() {
        let r = route_query("Error: ECONNREFUSED 127.0.0.1:5432 at src/db.rs:42");
        assert_eq!(r.kind, RouteKind::AiDirect);
        assert_eq!(r.default_ai_mode, AIMode::ExplainError);

        let r2 = route_query("NullPointerException");
        assert_eq!(r2.kind, RouteKind::AiDirect);
        assert_eq!(r2.default_ai_mode, AIMode::ExplainError);

        for short_err in ["permission denied", "failed to compile", "RuntimeException"] {
            let r_short = route_query(short_err);
            assert_eq!(r_short.kind, RouteKind::AiDirect, "{}", short_err);
            assert_eq!(r_short.default_ai_mode, AIMode::ExplainError, "{}", short_err);
        }
    }

    #[test]
    fn routes_chinese_short_terms_to_local_then_ai_and_sentences_to_ai_direct() {
        let short_term = route_query("电池续航");
        assert_eq!(short_term.kind, RouteKind::LocalThenAi);
        assert_eq!(short_term.default_ai_mode, AIMode::ExplainWordPlain);
        assert!(short_term.is_chinese);
        assert_eq!(short_term.normalized_query, "电池续航");

        let quoted_term = route_query("“采用”");
        assert_eq!(quoted_term.kind, RouteKind::LocalThenAi);
        assert_eq!(quoted_term.normalized_query, "采用");

        let sentence = route_query("我想把这段话润色成更地道的外企英文邮件");
        assert_eq!(sentence.kind, RouteKind::AiDirect);
        assert_eq!(sentence.default_ai_mode, AIMode::Translate);
        assert!(sentence.is_chinese);

        let punctuated = route_query("你好，世界");
        assert_eq!(punctuated.kind, RouteKind::AiDirect);
        assert_eq!(punctuated.default_ai_mode, AIMode::Translate);
    }
}
