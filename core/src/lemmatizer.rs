use std::collections::HashSet;

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ParsedExchange {
    pub lemma: Option<String>,
    pub summary: Vec<String>,
}

/// Parses ECDICT's `exchange` column, e.g. `p:adopted/d:adopted/i:adopting/3:adopts/0:adopt/1:p`.
pub fn parse_exchange(exchange: &str) -> ParsedExchange {
    let mut parsed = ParsedExchange::default();
    if exchange.trim().is_empty() {
        return parsed;
    }

    for part in exchange.split('/') {
        let Some((code, value)) = part.split_once(':') else {
            continue;
        };
        let value = value.trim();
        if value.is_empty() {
            continue;
        }
        match code.trim() {
            "0" => {
                parsed.lemma = Some(value.to_string());
            }
            "p" => parsed.summary.push(format!("过去式 {}", value)),
            "d" => parsed.summary.push(format!("过去分词 {}", value)),
            "i" => parsed.summary.push(format!("现在分词 {}", value)),
            "3" => parsed.summary.push(format!("三单 {}", value)),
            "r" => parsed.summary.push(format!("比较级 {}", value)),
            "t" => parsed.summary.push(format!("最高级 {}", value)),
            "s" => parsed.summary.push(format!("复数 {}", value)),
            _ => {}
        }
    }

    parsed
}

fn push_unique(out: &mut Vec<String>, seen: &mut HashSet<String>, candidate: String) {
    let trimmed = candidate.trim();
    if trimmed.len() >= 2 && seen.insert(trimmed.to_string()) {
        out.push(trimmed.to_string());
    }
}

fn is_vowel(c: char) -> bool {
    matches!(c, 'a' | 'e' | 'i' | 'o' | 'u')
}

fn has_doubled_trailing_consonant(stem: &str) -> bool {
    let mut chars = stem.chars();
    let Some(last) = chars.next_back() else {
        return false;
    };
    let Some(prev) = chars.next_back() else {
        return false;
    };
    if chars.next_back().is_none() {
        return false;
    }
    last.is_ascii_alphabetic()
        && last == prev
        && !is_vowel(last)
        && !matches!(last, 's' | 'l' | 'f' | 'z')
}

fn strip_doubled_trailing_consonant(stem: &str) -> Option<&str> {
    if !has_doubled_trailing_consonant(stem) {
        return None;
    }
    let last = stem.chars().next_back()?;
    Some(&stem[..stem.len() - last.len_utf8()])
}

fn irregular_lemma(word: &str) -> Option<&'static str> {
    match word {
        "am" | "is" | "are" | "was" | "were" | "been" | "being" => Some("be"),
        "has" | "had" | "having" => Some("have"),
        "does" | "did" | "done" | "doing" => Some("do"),
        "went" | "gone" | "goes" => Some("go"),
        "better" | "best" => Some("good"),
        "worse" | "worst" => Some("bad"),
        "freer" | "freed" => Some("free"),
        "agreed" => Some("agree"),
        "truly" => Some("true"),
        "duly" => Some("due"),
        "fully" => Some("full"),
        "wholly" => Some("whole"),
        "children" => Some("child"),
        "men" => Some("man"),
        "women" => Some("woman"),
        "people" => Some("person"),
        "feet" => Some("foot"),
        "teeth" => Some("tooth"),
        "mice" => Some("mouse"),
        "geese" => Some("goose"),
        "took" | "taken" => Some("take"),
        "gave" | "given" => Some("give"),
        "made" => Some("make"),
        "dealt" => Some("deal"),
        "found" => Some("find"),
        "thought" => Some("think"),
        "bought" => Some("buy"),
        "brought" => Some("bring"),
        "caught" => Some("catch"),
        "taught" => Some("teach"),
        "wrote" | "written" => Some("write"),
        "spoke" | "spoken" => Some("speak"),
        "chose" | "chosen" => Some("choose"),
        "broke" | "broken" => Some("break"),
        "built" => Some("build"),
        "sent" => Some("send"),
        "spent" => Some("spend"),
        "kept" => Some("keep"),
        "left" => Some("leave"),
        "met" => Some("meet"),
        "paid" => Some("pay"),
        "said" => Some("say"),
        "saw" | "seen" => Some("see"),
        "shown" | "showed" => Some("show"),
        "ran" => Some("run"),
        "began" | "begun" => Some("begin"),
        "got" | "gotten" => Some("get"),
        "felt" => Some("feel"),
        "held" => Some("hold"),
        "knew" | "known" => Some("know"),
        "led" => Some("lead"),
        "lost" => Some("lose"),
        "meant" => Some("mean"),
        "sat" => Some("sit"),
        "stood" => Some("stand"),
        "told" => Some("tell"),
        "understood" => Some("understand"),
        "won" => Some("win"),
        "drove" | "driven" => Some("drive"),
        "ate" | "eaten" => Some("eat"),
        "fell" | "fallen" => Some("fall"),
        "flew" | "flown" => Some("fly"),
        "forgot" | "forgotten" => Some("forget"),
        "grew" | "grown" => Some("grow"),
        "heard" => Some("hear"),
        "rode" | "ridden" => Some("ride"),
        "rose" | "risen" => Some("rise"),
        "sold" => Some("sell"),
        "slept" => Some("sleep"),
        "wore" | "worn" => Some("wear"),
        "criteria" => Some("criterion"),
        "phenomena" => Some("phenomenon"),
        "indices" => Some("index"),
        "analyses" => Some("analysis"),
        "axes" => Some("axis"),
        "crises" => Some("crisis"),
        _ => None,
    }
}

fn is_ly_exception(word: &str) -> bool {
    matches!(
        word,
        "apply"
            | "reply"
            | "supply"
            | "comply"
            | "imply"
            | "multiply"
            | "rely"
            | "early"
            | "only"
            | "family"
            | "ally"
            | "bully"
            | "rally"
            | "tally"
            | "belly"
            | "jelly"
            | "silly"
            | "ugly"
            | "holy"
            | "daily"
            | "july"
            | "lily"
            | "italy"
            | "assembly"
            | "monopoly"
            | "anomaly"
            | "butterfly"
            | "firefly"
    )
}

fn is_er_exception(word: &str) -> bool {
    word.ends_with("eer")
        || matches!(
            word,
            "career"
                | "water"
                | "other"
                | "after"
                | "under"
                | "never"
                | "ever"
                | "over"
                | "paper"
                | "power"
                | "order"
                | "number"
                | "member"
                | "center"
                | "matter"
                | "letter"
                | "proper"
                | "clever"
                | "bitter"
                | "silver"
                | "butter"
                | "corner"
                | "border"
                | "finger"
                | "dinner"
                | "winter"
                | "summer"
                | "mother"
                | "father"
                | "sister"
                | "brother"
                | "master"
                | "chapter"
                | "partner"
                | "server"
                | "driver"
                | "worker"
                | "folder"
                | "buffer"
                | "filter"
                | "render"
                | "cluster"
                | "trigger"
                | "character"
        )
}

fn is_est_exception(word: &str) -> bool {
    matches!(
        word,
        "forest"
            | "honest"
            | "modest"
            | "interest"
            | "request"
            | "suggest"
            | "invest"
            | "arrest"
            | "contest"
            | "protest"
            | "harvest"
            | "digest"
            | "manifest"
            | "tempest"
            | "earnest"
            | "conquest"
            | "inquest"
            | "bequest"
            | "guest"
            | "chest"
            | "crest"
            | "quest"
            | "wrest"
            | "priest"
    )
}

fn is_ed_exception(word: &str) -> bool {
    matches!(
        word,
        "need"
            | "seed"
            | "feed"
            | "weed"
            | "speed"
            | "bleed"
            | "breed"
            | "creed"
            | "greed"
            | "steed"
            | "tweed"
            | "indeed"
            | "exceed"
            | "proceed"
            | "succeed"
            | "hundred"
            | "sacred"
            | "wicked"
            | "naked"
            | "hatred"
            | "kindred"
    )
}

fn is_s_exception(word: &str) -> bool {
    matches!(
        word,
        "goods"
            | "news"
            | "series"
            | "species"
            | "means"
            | "politics"
            | "physics"
            | "economics"
            | "mathematics"
            | "athletics"
            | "thanks"
            | "clothes"
            | "headquarters"
            | "crossroads"
    )
}

fn candidate_single_word_lemmas(raw_word: &str) -> Vec<String> {
    let word = raw_word
        .trim()
        .trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '\'' && c != '-')
        .to_ascii_lowercase();

    let mut out = Vec::new();
    let mut seen = HashSet::new();
    if word.len() < 2 {
        return out;
    }

    // 1. Irregular table (also supports 2-letter irregulars like "am", "is")
    if let Some(base) = irregular_lemma(&word) {
        push_unique(&mut out, &mut seen, base.to_string());
    }

    if word.len() < 3 {
        out.retain(|c| c != &word);
        return out;
    }

    // Strip possessive `'s` or `’s`
    if let Some(stem) = word.strip_suffix("'s").or_else(|| word.strip_suffix("’s")) {
        push_unique(&mut out, &mut seen, stem.to_string());
    }

    // 2. Adverb forms (-ily, -bly, -ically, -ly)
    if !is_ly_exception(&word) {
        if let Some(stem) = word.strip_suffix("ily") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, format!("{}y", stem));
            }
        }
        if let Some(stem) = word.strip_suffix("bly") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, format!("{}ble", stem));
            }
        }
        if let Some(stem) = word.strip_suffix("ically") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, format!("{}ic", stem));
                push_unique(&mut out, &mut seen, format!("{}ical", stem));
            }
        }
        if let Some(stem) = word.strip_suffix("ly") {
            if stem.len() >= 4 {
                push_unique(&mut out, &mut seen, stem.to_string());
                push_unique(&mut out, &mut seen, format!("{}e", stem));
                if stem
                    .as_bytes()
                    .last()
                    .is_some_and(|b| matches!(b, b'b' | b'd' | b'g' | b'k' | b'p' | b't'))
                {
                    push_unique(&mut out, &mut seen, format!("{}le", stem));
                }
            }
        }
    }

    // 3. Past tense / participle (-ied, -ed)
    if !is_ed_exception(&word) {
        if let Some(stem) = word.strip_suffix("ied") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, format!("{}y", stem));
            }
        }
        if let Some(stem) = word.strip_suffix("ed") {
            if stem.len() >= 2 {
                if let Some(single) = strip_doubled_trailing_consonant(stem) {
                    push_unique(&mut out, &mut seen, single.to_string());
                }
                push_unique(&mut out, &mut seen, stem.to_string());
                push_unique(&mut out, &mut seen, format!("{}e", stem));
            }
        }
    }

    // 4. Progressive / gerund (-ing)
    if let Some(stem) = word.strip_suffix("ying") {
        if !stem.is_empty() {
            push_unique(&mut out, &mut seen, format!("{}ie", stem));
            push_unique(&mut out, &mut seen, format!("{}y", stem));
        }
    }
    if let Some(stem) = word.strip_suffix("ing") {
        if stem.len() >= 2 {
            if let Some(single) = strip_doubled_trailing_consonant(stem) {
                push_unique(&mut out, &mut seen, single.to_string());
            }
            push_unique(&mut out, &mut seen, stem.to_string());
            push_unique(&mut out, &mut seen, format!("{}e", stem));
        }
    }

    // 5. Plural / 3rd-person singular (-ies, -ves, -es, -s)
    if !is_s_exception(&word) {
        if let Some(stem) = word.strip_suffix("ies") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, format!("{}y", stem));
            }
        }
        if let Some(stem) = word.strip_suffix("ves") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, format!("{}f", stem));
                push_unique(&mut out, &mut seen, format!("{}fe", stem));
            }
        }
        if let Some(stem) = word.strip_suffix("es") {
            if stem.len() >= 2 {
                push_unique(&mut out, &mut seen, stem.to_string());
                push_unique(&mut out, &mut seen, format!("{}e", stem));
            }
        }
        if let Some(stem) = word.strip_suffix('s') {
            if stem.len() >= 2 && !word.ends_with("ss") {
                push_unique(&mut out, &mut seen, stem.to_string());
            }
        }
    }

    // 6. Comparative / superlative (-ier, -iest, -er, -est)
    if let Some(stem) = word.strip_suffix("ier") {
        if stem.len() >= 2 {
            push_unique(&mut out, &mut seen, format!("{}y", stem));
        }
    }
    if let Some(stem) = word.strip_suffix("iest") {
        if stem.len() >= 2 {
            push_unique(&mut out, &mut seen, format!("{}y", stem));
        }
    }
    if !is_er_exception(&word) {
        if let Some(stem) = word.strip_suffix("er") {
            if stem.len() >= 3 {
                if let Some(single) = strip_doubled_trailing_consonant(stem) {
                    push_unique(&mut out, &mut seen, single.to_string());
                }
                push_unique(&mut out, &mut seen, stem.to_string());
                push_unique(&mut out, &mut seen, format!("{}e", stem));
            }
        }
    }
    if !is_est_exception(&word) {
        if let Some(stem) = word.strip_suffix("est") {
            if stem.len() >= 3 {
                if let Some(single) = strip_doubled_trailing_consonant(stem) {
                    push_unique(&mut out, &mut seen, single.to_string());
                }
                push_unique(&mut out, &mut seen, stem.to_string());
                push_unique(&mut out, &mut seen, format!("{}e", stem));
            }
        }
    }

    out.retain(|c| c != &word);
    out
}

/// Generates prioritized base-form candidates for an English word or 2-3 word phrase.
/// Does NOT include the input word itself unless produced via normalization.
pub fn candidate_lemmas(raw: &str) -> Vec<String> {
    let cleaned = raw
        .trim()
        .trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '\'' && c != '-')
        .to_ascii_lowercase();

    if cleaned.len() < 2 {
        return Vec::new();
    }

    let tokens: Vec<&str> = cleaned.split_whitespace().collect();
    if tokens.len() == 1 {
        return candidate_single_word_lemmas(tokens[0]);
    }

    // Leading-verb lemmatization for 2-3 word phrases (e.g. "dealing with" -> "deal with")
    if (2..=3).contains(&tokens.len()) {
        let rest = tokens[1..].join(" ");
        let normalized_input = tokens.join(" ");
        let mut out = Vec::new();
        let mut seen = HashSet::new();
        for lead_lemma in candidate_single_word_lemmas(tokens[0]) {
            let phrase = format!("{} {}", lead_lemma, rest);
            if phrase != normalized_input {
                push_unique(&mut out, &mut seen, phrase);
            }
        }
        return out;
    }

    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generates_expected_candidates() {
        assert!(candidate_lemmas("adopted").contains(&"adopt".to_string()));
        assert!(candidate_lemmas("efficiently").contains(&"efficient".to_string()));
        assert!(candidate_lemmas("compatibly").contains(&"compatible".to_string()));
        assert!(candidate_lemmas("subtly").contains(&"subtle".to_string()));
        assert!(candidate_lemmas("running").contains(&"run".to_string()));
        assert!(candidate_lemmas("studies").contains(&"study".to_string()));
        assert!(candidate_lemmas("went").contains(&"go".to_string()));
        assert!(candidate_lemmas("better").contains(&"good".to_string()));
        assert!(candidate_lemmas("children").contains(&"child".to_string()));
        assert!(candidate_lemmas("improved").contains(&"improve".to_string()));
    }

    #[test]
    fn utf8_inputs_never_panic() {
        let _ = candidate_lemmas("cafééed");
        let _ = candidate_lemmas("一一ing");
        let _ = candidate_lemmas("日本語ed");
        let _ = candidate_lemmas("überer");
        let _ = candidate_lemmas("überest");
        assert!(!has_doubled_trailing_consonant("caféé"));
        assert!(!has_doubled_trailing_consonant("一一"));
    }

    #[test]
    fn avoids_heuristic_false_positives() {
        assert!(!candidate_lemmas("apply").contains(&"app".to_string()));
        assert!(!candidate_lemmas("apply").contains(&"apple".to_string()));
        assert!(!candidate_lemmas("early").contains(&"ear".to_string()));
        assert!(!candidate_lemmas("career").contains(&"care".to_string()));
        assert!(!candidate_lemmas("forest").contains(&"for".to_string()));
        assert!(!candidate_lemmas("goods").contains(&"good".to_string()));
    }

    #[test]
    fn lemmatizes_leading_verb_in_short_phrases() {
        assert!(candidate_lemmas("dealing with").contains(&"deal with".to_string()));
        assert!(candidate_lemmas("dealt with").contains(&"deal with".to_string()));
        assert!(candidate_lemmas("checked out").contains(&"check out".to_string()));
        assert!(candidate_lemmas("making sure").contains(&"make sure".to_string()));
        assert!(candidate_lemmas("made a decision").contains(&"make a decision".to_string()));
    }

    #[test]
    fn parses_ecdict_exchange_column() {
        let parsed = parse_exchange("p:adopted/d:adopted/i:adopting/3:adopts/0:adopt/1:p");
        assert_eq!(parsed.lemma.as_deref(), Some("adopt"));
        assert!(parsed.summary.iter().any(|s| s.contains("过去式 adopted")));
        assert!(parsed.summary.iter().any(|s| s.contains("现在分词 adopting")));
    }
}
