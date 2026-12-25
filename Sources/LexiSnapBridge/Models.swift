import Foundation

public enum LexiSnapBridgeError: Error, LocalizedError, Sendable {
    case engineInitFailed
    case nullResponse
    case invalidUTF8
    case coreError(String)
    case decodingFailed(String)
    case httpError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .engineInitFailed:
            return "无法初始化 LexiSnap 核心引擎"
        case .nullResponse:
            return "核心引擎返回空结果"
        case .invalidUTF8:
            return "核心引擎返回了无效的 UTF-8 数据"
        case .coreError(let msg):
            return msg
        case .decodingFailed(let msg):
            return "数据解析失败：\(msg)"
        case .httpError(let code, let msg):
            return "HTTP \(code)：\(msg)"
        }
    }
}

struct FfiEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: String?
}

public struct DictionaryEntry: Codable, Equatable, Sendable {
    public let word: String
    public let phonetic: String
    public let definition: String
    public let translation: String
    public let conciseTranslation: [String]
    public let pos: String
    public let collins: Int
    public let oxford: Bool
    public let tags: [String]
    public let bnc: Int
    public let frq: Int
    public let exchange: String
    public let exchangeSummary: [String]

    enum CodingKeys: String, CodingKey {
        case word, phonetic, definition, translation, pos, collins, oxford, tags, bnc, frq, exchange
        case conciseTranslation = "concise_translation"
        case exchangeSummary = "exchange_summary"
    }
}

public struct DictionaryLookupResult: Codable, Equatable, Sendable {
    public let query: String
    public let matchedWord: String
    public let lemma: String?
    public let entry: DictionaryEntry
    public let baseEntry: DictionaryEntry?
    public let elapsedMicros: UInt64

    enum CodingKeys: String, CodingKey {
        case query, lemma, entry
        case matchedWord = "matched_word"
        case baseEntry = "base_entry"
        case elapsedMicros = "elapsed_micros"
    }

    public var primaryEntry: DictionaryEntry {
        baseEntry ?? entry
    }
}

public struct ReverseLookupResult: Codable, Equatable, Sendable {
    public let query: String
    public let entries: [DictionaryEntry]
    public let elapsedMicros: UInt64

    enum CodingKeys: String, CodingKey {
        case query, entries
        case elapsedMicros = "elapsed_micros"
    }
}

public struct DictionaryStatus: Codable, Equatable, Sendable {
    public let available: Bool
    public let path: String
    public let entryCount: UInt64
    public let isSample: Bool

    public init(available: Bool = false, path: String = "", entryCount: UInt64 = 0, isSample: Bool = true) {
        self.available = available
        self.path = path
        self.entryCount = entryCount
        self.isSample = isSample
    }

    enum CodingKeys: String, CodingKey {
        case available, path
        case entryCount = "entry_count"
        case isSample = "is_sample"
    }
}

public enum VocabTier: String, Codable, Equatable, Sendable {
    case guessing
    case recognize
    case active
    case mastered

    public var shortLabel: String {
        switch self {
        case .guessing: return "① 靠猜/易串义"
        case .recognize: return "② 一眼看懂"
        case .active: return "③ 能主动用"
        case .mastered: return "④ 拼写熟练"
        }
    }
}

public struct ConfusableEntry: Codable, Equatable, Sendable {
    public let word: String
    public let realMeaning: String
    public let confusedWith: String
    public let distinction: String
    public let status: String

    enum CodingKeys: String, CodingKey {
        case word, distinction, status
        case realMeaning = "real_meaning"
        case confusedWith = "confused_with"
    }
}

public struct TrackedWordEntry: Codable, Equatable, Sendable {
    public let rawTerm: String
    public let keys: [String]
    public let meaning: String
    public let category: String
    public let note: String
    public let tier: VocabTier
    public let tierBadge: String
    public let lastSeen: String
    public let nextReview: String

    enum CodingKeys: String, CodingKey {
        case keys, meaning, category, note, tier
        case rawTerm = "raw_term"
        case tierBadge = "tier_badge"
        case lastSeen = "last_seen"
        case nextReview = "next_review"
    }
}

public struct VocabMatch: Codable, Equatable, Sendable {
    public let confusable: ConfusableEntry?
    public let tracked: TrackedWordEntry?
    public let inInbox: Bool
    public let vocabFileAvailable: Bool

    public init(
        confusable: ConfusableEntry?,
        tracked: TrackedWordEntry?,
        inInbox: Bool,
        vocabFileAvailable: Bool
    ) {
        self.confusable = confusable
        self.tracked = tracked
        self.inInbox = inInbox
        self.vocabFileAvailable = vocabFileAvailable
    }

    public func withInInbox(_ inInbox: Bool) -> VocabMatch {
        VocabMatch(
            confusable: confusable,
            tracked: tracked,
            inInbox: inInbox,
            vocabFileAvailable: vocabFileAvailable
        )
    }

    enum CodingKeys: String, CodingKey {
        case confusable, tracked
        case inInbox = "in_inbox"
        case vocabFileAvailable = "vocab_file_available"
    }
}

public struct VocabSummary: Codable, Equatable, Sendable {
    public let available: Bool
    public let path: String
    public let confusableCount: Int
    public let trackedCount: Int
    public let tier1Count: Int
    public let tier2Count: Int
    public let tier3Count: Int
    public let tier4Count: Int
    public let inboxCount: Int

    public init(
        available: Bool = false,
        path: String = "",
        confusableCount: Int = 0,
        trackedCount: Int = 0,
        tier1Count: Int = 0,
        tier2Count: Int = 0,
        tier3Count: Int = 0,
        tier4Count: Int = 0,
        inboxCount: Int = 0
    ) {
        self.available = available
        self.path = path
        self.confusableCount = confusableCount
        self.trackedCount = trackedCount
        self.tier1Count = tier1Count
        self.tier2Count = tier2Count
        self.tier3Count = tier3Count
        self.tier4Count = tier4Count
        self.inboxCount = inboxCount
    }

    enum CodingKeys: String, CodingKey {
        case available, path
        case confusableCount = "confusable_count"
        case trackedCount = "tracked_count"
        case tier1Count = "tier1_count"
        case tier2Count = "tier2_count"
        case tier3Count = "tier3_count"
        case tier4Count = "tier4_count"
        case inboxCount = "inbox_count"
    }
}

public enum AddInboxStatus: String, Codable, Equatable, Sendable {
    case added
    case alreadyExists = "already_exists"
    case fileNotFound = "file_not_found"
    case sectionNotFound = "section_not_found"
    case error
}

public struct AddInboxResult: Codable, Equatable, Sendable {
    public let status: AddInboxStatus
    public let message: String
    public let appendedLine: String?

    enum CodingKeys: String, CodingKey {
        case status, message
        case appendedLine = "appended_line"
    }
}

public enum AIMode: String, Codable, Equatable, CaseIterable, Identifiable, Sendable {
    case explainWordPlain = "explain_word_plain"
    case translate = "translate"
    case polish = "polish"
    case summarize = "summarize"
    case explainSentencePlain = "explain_sentence_plain"
    case explainError = "explain_error"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .explainWordPlain: return "词典精解"
        case .translate: return "翻译"
        case .polish: return "润色"
        case .summarize: return "总结"
        case .explainSentencePlain: return "句法拆解"
        case .explainError: return "代码/报错"
        }
    }
}

public enum RouteKind: String, Codable, Equatable, Sendable {
    case localThenAi = "local_then_ai"
    case aiDirect = "ai_direct"
}

public struct QueryRoute: Codable, Equatable, Sendable {
    public let kind: RouteKind
    public let defaultAIMode: AIMode
    public let normalizedQuery: String
    public let isChinese: Bool
    public let wordCount: Int

    enum CodingKeys: String, CodingKey {
        case kind
        case defaultAIMode = "default_ai_mode"
        case normalizedQuery = "normalized_query"
        case isChinese = "is_chinese"
        case wordCount = "word_count"
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var apiBaseURL: String
    public var apiKey: String
    public var model: String
    public var customPrompt: String
    public var autoStreamAIForWords: Bool
    public var autoStreamAIForOCR: Bool
    public var vocabFilePath: String
    public var ecdictDBPath: String
    public var speechVoice: String
    public var speechRate: Float
    public var hotkeyLookup: String
    public var hotkeyOCR: String
    public var hotkeyQuickInput: String

    public init(
        apiBaseURL: String = "https://api.openai.com/v1",
        apiKey: String = "",
        model: String = "gpt-4o-mini",
        customPrompt: String = "",
        autoStreamAIForWords: Bool = true,
        autoStreamAIForOCR: Bool = false,
        vocabFilePath: String = "",
        ecdictDBPath: String = "",
        speechVoice: String = "en-US",
        speechRate: Float = 0.48,
        hotkeyLookup: String = "opt+d",
        hotkeyOCR: String = "opt+shift+o",
        hotkeyQuickInput: String = "opt+shift+l"
    ) {
        self.apiBaseURL = apiBaseURL
        self.apiKey = apiKey
        self.model = model
        self.customPrompt = customPrompt
        self.autoStreamAIForWords = autoStreamAIForWords
        self.autoStreamAIForOCR = autoStreamAIForOCR
        self.vocabFilePath = vocabFilePath
        self.ecdictDBPath = ecdictDBPath
        self.speechVoice = speechVoice
        self.speechRate = speechRate
        self.hotkeyLookup = hotkeyLookup
        self.hotkeyOCR = hotkeyOCR
        self.hotkeyQuickInput = hotkeyQuickInput
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiBaseURL = try c.decodeIfPresent(String.self, forKey: .apiBaseURL) ?? "https://api.openai.com/v1"
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? "gpt-4o-mini"
        customPrompt = try c.decodeIfPresent(String.self, forKey: .customPrompt) ?? ""
        autoStreamAIForWords = try c.decodeIfPresent(Bool.self, forKey: .autoStreamAIForWords) ?? true
        autoStreamAIForOCR = try c.decodeIfPresent(Bool.self, forKey: .autoStreamAIForOCR) ?? false
        vocabFilePath = try c.decodeIfPresent(String.self, forKey: .vocabFilePath) ?? ""
        ecdictDBPath = try c.decodeIfPresent(String.self, forKey: .ecdictDBPath) ?? ""
        speechVoice = try c.decodeIfPresent(String.self, forKey: .speechVoice) ?? "en-US"
        speechRate = try c.decodeIfPresent(Float.self, forKey: .speechRate) ?? 0.48
        hotkeyLookup = try c.decodeIfPresent(String.self, forKey: .hotkeyLookup) ?? "opt+d"
        hotkeyOCR = try c.decodeIfPresent(String.self, forKey: .hotkeyOCR) ?? "opt+shift+o"
        hotkeyQuickInput = try c.decodeIfPresent(String.self, forKey: .hotkeyQuickInput) ?? "opt+shift+l"
    }

    enum CodingKeys: String, CodingKey {
        case apiBaseURL = "api_base_url"
        case apiKey = "api_key"
        case model
        case customPrompt = "custom_prompt"
        case autoStreamAIForWords = "auto_stream_ai_for_words"
        case autoStreamAIForOCR = "auto_stream_ai_for_ocr"
        case vocabFilePath = "vocab_file_path"
        case ecdictDBPath = "ecdict_db_path"
        case speechVoice = "speech_voice"
        case speechRate = "speech_rate"
        case hotkeyLookup = "hotkey_lookup"
        case hotkeyOCR = "hotkey_ocr"
        case hotkeyQuickInput = "hotkey_quick_input"
    }
}

public struct LocalLookupResponse: Codable, Equatable, Sendable {
    public let query: String
    public let route: QueryRoute
    public let dictionary: DictionaryLookupResult?
    public let reverseDictionary: ReverseLookupResult?
    public let vocab: VocabMatch
    public let lookupCount: UInt32
    public let sourceApp: String?
    public let elapsedMicros: UInt64
    public let dictionaryAvailable: Bool

    public init(
        query: String,
        route: QueryRoute,
        dictionary: DictionaryLookupResult?,
        reverseDictionary: ReverseLookupResult? = nil,
        vocab: VocabMatch,
        lookupCount: UInt32,
        sourceApp: String?,
        elapsedMicros: UInt64,
        dictionaryAvailable: Bool
    ) {
        self.query = query
        self.route = route
        self.dictionary = dictionary
        self.reverseDictionary = reverseDictionary
        self.vocab = vocab
        self.lookupCount = lookupCount
        self.sourceApp = sourceApp
        self.elapsedMicros = elapsedMicros
        self.dictionaryAvailable = dictionaryAvailable
    }

    public func withInInbox(_ inInbox: Bool) -> LocalLookupResponse {
        LocalLookupResponse(
            query: query,
            route: route,
            dictionary: dictionary,
            reverseDictionary: reverseDictionary,
            vocab: vocab.withInInbox(inInbox),
            lookupCount: lookupCount,
            sourceApp: sourceApp,
            elapsedMicros: elapsedMicros,
            dictionaryAvailable: dictionaryAvailable
        )
    }

    enum CodingKeys: String, CodingKey {
        case query, route, dictionary, vocab
        case reverseDictionary = "reverse_dictionary"
        case lookupCount = "lookup_count"
        case sourceApp = "source_app"
        case elapsedMicros = "elapsed_micros"
        case dictionaryAvailable = "dictionary_available"
    }
}

public struct AIRequestSpec: Codable, Equatable, Sendable {
    public let url: String
    public let headers: [[String]]
    public let bodyJSON: String
    public let mode: AIMode

    enum CodingKeys: String, CodingKey {
        case url, headers, mode
        case bodyJSON = "body_json"
    }
}

public enum SseEvent: Equatable, Sendable, Decodable {
    case delta(String)
    case reasoning(String)
    case done
    case error(String)

    enum CodingKeys: String, CodingKey {
        case type, text, message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "delta":
            self = .delta(try container.decode(String.self, forKey: .text))
        case "reasoning":
            self = .reasoning(try container.decode(String.self, forKey: .text))
        case "done":
            self = .done
        case "error":
            self = .error(try container.decode(String.self, forKey: .message))
        default:
            self = .error("Unknown SSE event type: \(type)")
        }
    }
}

public struct LookupHistoryEntry: Codable, Equatable, Sendable, Identifiable {
    public let term: String
    public let count: UInt32
    public let lastLookedUp: String

    public var id: String { term }

    enum CodingKeys: String, CodingKey {
        case term, count
        case lastLookedUp = "last_looked_up"
    }
}
