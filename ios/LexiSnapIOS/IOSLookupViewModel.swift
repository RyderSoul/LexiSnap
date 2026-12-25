import Foundation
import SwiftUI
import UIKit

public enum AppTab: Hashable, Sendable {
    case lookup
    case ocr
    case settings
}

@MainActor
public final class IOSLookupViewModel: ObservableObject {
    public static let shared = IOSLookupViewModel()

    public let engine: LexiSnapEngineClient?
    public let engineInitError: String?
    public let ocrService: IOSOCRService
    private let aiClient: AIStreamClient
    private let speechService: IOSSpeechService

    private static let clipboardPromptDefaultsKey = "lexisnap.ios.promptClipboardOnForeground"
    private static let maxAITextChars = 65_536
    private static let maxAIReasoningChars = 32_768
    private static let maxExternalQueryChars = 500
    private static let maxVocabFileBytes = 10 * 1024 * 1024 // 10 MB

    @Published public var selectedTab: AppTab = .lookup
    @Published public var queryText: String = ""
    @Published public var sourceLabel: String = "LexiSnap iOS"
    @Published public var localResponse: LocalLookupResponse?
    @Published public var selectedAIMode: AIMode = .explainWordPlain
    @Published public var aiText: String = ""
    @Published public var aiReasoning: String = ""
    @Published public var isStreamingAI: Bool = false
    @Published public var aiError: String?

    /// Default false: when enabled, foregrounding checks `changeCount` + `hasStrings` ONLY
    /// (never calls `UIPasteboard.general.string`) and shows a system `PasteButton` banner.
    @Published public var promptClipboardOnForeground: Bool {
        didSet {
            UserDefaults.standard.set(promptClipboardOnForeground, forKey: Self.clipboardPromptDefaultsKey)
            if !promptClipboardOnForeground {
                hasClipboardPrompt = false
            }
        }
    }
    @Published public var hasClipboardPrompt: Bool = false
    @Published public var recentHistory: [LookupHistoryEntry] = []

    @Published public var toastMessage: String?
    @Published public var toastIsError: Bool = false

    @Published public var settings: AppSettings
    @Published public var dictionaryStatus: DictionaryStatus
    @Published public var vocabSummary: VocabSummary

    @Published public var connectionTestMessage: String?
    @Published public var isTestingConnection: Bool = false
    @Published public var availableModels: [String] = []
    @Published public var isFetchingModels: Bool = false
    @Published public var fetchModelsError: String?
    @Published public var isImportingDictionary: Bool = false

    private var aiTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var activeStreamID: UInt64 = 0
    private var aiTextCharCount: Int = 0
    private var aiReasoningCharCount: Int = 0
    private var connectionTestGeneration: UInt64 = 0
    private var fetchModelsGeneration: UInt64 = 0
    private var lastSubmittedRawQuery: String = ""
    private var lastSeenPasteboardChangeCount: Int = UIPasteboard.general.changeCount

    public init(
        aiClient: AIStreamClient = AIStreamClient(),
        speechService: IOSSpeechService = IOSSpeechService(),
        ocrService: IOSOCRService = IOSOCRService()
    ) {
        self.aiClient = aiClient
        self.speechService = speechService
        self.ocrService = ocrService
        self.promptClipboardOnForeground = UserDefaults.standard.bool(forKey: Self.clipboardPromptDefaultsKey)

        let dataDir = LexiSnapEngineClient.defaultDataDirectory
        let bundledSample = Bundle.main.url(forResource: "sample_ecdict", withExtension: "sqlite")
        do {
            let client = try LexiSnapEngineClient(dataDir: dataDir, bundledSampleDB: bundledSample)
            self.engine = client
            self.engineInitError = nil
            self.settings = (try? client.getSettings()) ?? AppSettings()
            self.dictionaryStatus = (try? client.dictionaryStatus()) ?? DictionaryStatus()
            self.vocabSummary = (try? client.vocabSummary()) ?? VocabSummary()
            self.recentHistory = (try? client.topHistory(limit: 12)) ?? []
        } catch {
            self.engine = nil
            self.engineInitError = error.localizedDescription
            self.settings = AppSettings()
            self.dictionaryStatus = DictionaryStatus()
            self.vocabSummary = VocabSummary()
            self.recentHistory = []
        }
    }

    public static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? LexiSnapEngineClient.defaultDataDirectory
    }

    // MARK: - Clipboard Quick Lookup (Zero Passive Paste)

    public func checkClipboardOnForeground() {
        let pb = UIPasteboard.general
        let currentCount = pb.changeCount
        guard promptClipboardOnForeground else {
            lastSeenPasteboardChangeCount = currentCount
            hasClipboardPrompt = false
            return
        }
        guard currentCount != lastSeenPasteboardChangeCount else { return }
        lastSeenPasteboardChangeCount = currentCount

        // Only inspect metadata (`hasStrings`), NEVER read `pb.string` passively.
        if pb.hasStrings {
            hasClipboardPrompt = true
        }
    }

    public func handlePastedStrings(_ strings: [String]) {
        hasClipboardPrompt = false
        lastSeenPasteboardChangeCount = UIPasteboard.general.changeCount
        guard let raw = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            showToast("剪贴板中没有可用文字", isError: true)
            return
        }
        selectedTab = .lookup
        performLookup(text: raw, sourceApp: "剪贴板")
    }

    public func dismissClipboardPrompt() {
        hasClipboardPrompt = false
        lastSeenPasteboardChangeCount = UIPasteboard.general.changeCount
    }

    // MARK: - Deep Link & Intent Entrypoints

    public func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "lexisnap",
              url.host?.lowercased() == "lookup" else {
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard let raw = components?.queryItems?.first(where: { $0.name == "q" || $0.name == "text" })?.value else {
            return
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard trimmed.count <= Self.maxExternalQueryChars else {
            showToast("外部链接查询超过 \(Self.maxExternalQueryChars) 字上限，已忽略", isError: true)
            return
        }
        selectedTab = .lookup
        // External URL scheme defaults to local-only lookup; user can manually trigger AI.
        performLookup(text: trimmed, sourceApp: "外部链接", autoSendAI: false)
    }

    public func receiveOCRText(_ text: String, forceAI: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        selectedTab = .lookup
        if forceAI {
            performLookup(text: trimmed, sourceApp: "iOS OCR", autoSendAI: false)
            selectedAIMode = .translate
            startAIStream(query: trimmed, mode: .translate)
        } else {
            performLookup(
                text: trimmed,
                sourceApp: "iOS OCR",
                autoSendAI: settings.autoStreamAIForOCR
            )
        }
    }

    // MARK: - Lookup & AI Streaming

    public func performLookup(text: String, sourceApp: String? = nil, autoSendAI: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        queryText = trimmed
        if let sourceApp, !sourceApp.isEmpty {
            self.sourceLabel = sourceApp
        }

        stopAIStream()
        aiText = ""
        aiReasoning = ""
        aiTextCharCount = 0
        aiReasoningCharCount = 0
        aiError = nil

        guard !trimmed.isEmpty else {
            lastSubmittedRawQuery = ""
            localResponse = nil
            return
        }

        guard let engine else {
            aiError = "引擎尚未初始化：\(engineInitError ?? "未知错误")"
            return
        }

        lastSubmittedRawQuery = trimmed

        do {
            let resp = try engine.lookupLocal(query: trimmed, sourceApp: self.sourceLabel)
            localResponse = resp
            selectedAIMode = resp.route.defaultAIMode
            refreshHistory()

            let canStreamAI = canSendAIRequest(with: settings)

            switch resp.route.kind {
            case .localThenAi:
                if autoSendAI && canStreamAI && settings.autoStreamAIForWords {
                    startAIStream(query: resp.query, mode: selectedAIMode)
                }
            case .aiDirect:
                if autoSendAI {
                    if canStreamAI {
                        startAIStream(query: resp.query, mode: selectedAIMode)
                    } else {
                        aiError = "当前为长句/段落，请在「设置」配置 AI API Key 后即可流式翻译与解释。"
                    }
                }
            }
        } catch {
            aiError = "查词失败：\(error.localizedDescription)"
        }
    }

    public func switchAIMode(_ mode: AIMode) {
        selectedAIMode = mode
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return }
        if !matchesCurrentLocalQuery(trimmedInput) {
            performLookup(text: trimmedInput, sourceApp: sourceLabel, autoSendAI: false)
            selectedAIMode = mode
        }
        let target = resolveActiveQueryForAction()
        guard !target.isEmpty else { return }
        startAIStream(query: target, mode: mode)
    }

    public func triggerAIExplanation() {
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return }
        let modeToUse: AIMode
        if !matchesCurrentLocalQuery(trimmedInput) {
            performLookup(text: trimmedInput, sourceApp: sourceLabel, autoSendAI: false)
            modeToUse = localResponse?.route.defaultAIMode ?? selectedAIMode
            selectedAIMode = modeToUse
        } else {
            modeToUse = selectedAIMode
        }
        let target = resolveActiveQueryForAction()
        guard !target.isEmpty else { return }
        startAIStream(query: target, mode: modeToUse)
    }

    public func stopAIStream() {
        activeStreamID &+= 1
        aiTask?.cancel()
        aiTask = nil
        isStreamingAI = false
    }

    private func offlineContextHint(for query: String) -> String? {
        guard let local = localResponse,
              local.query.caseInsensitiveCompare(query) == .orderedSame else {
            return nil
        }
        if let dict = local.dictionary {
            let concise = dict.primaryEntry.conciseTranslation.prefix(2).joined(separator: "; ")
            if !concise.isEmpty {
                return "\(dict.primaryEntry.word): \(concise)"
            }
        }
        return nil
    }

    private func startAIStream(query: String, mode: AIMode) {
        guard let engine else {
            aiError = "核心引擎未初始化"
            return
        }
        stopAIStream()
        aiText = ""
        aiReasoning = ""
        aiTextCharCount = 0
        aiReasoningCharCount = 0
        aiError = nil

        let spec: AIRequestSpec
        do {
            // Never leak local source labels (e.g. clipboard/OCR/app name) in contextHint.
            spec = try engine.buildAIRequest(
                query: query,
                mode: mode,
                contextHint: offlineContextHint(for: query)
            )
        } catch {
            aiError = error.localizedDescription
            return
        }

        let streamID = activeStreamID
        isStreamingAI = true
        aiTask = Task {
            do {
                for try await event in aiClient.stream(spec: spec) {
                    guard !Task.isCancelled, self.activeStreamID == streamID else { return }
                    switch event {
                    case .delta(let text):
                        if self.aiTextCharCount < Self.maxAITextChars {
                            let remaining = Self.maxAITextChars - self.aiTextCharCount
                            let chunk = text.count <= remaining ? text : String(text.prefix(remaining))
                            self.aiText.append(chunk)
                            self.aiTextCharCount += chunk.count
                        }
                    case .reasoning(let text):
                        if self.aiReasoningCharCount < Self.maxAIReasoningChars {
                            let remaining = Self.maxAIReasoningChars - self.aiReasoningCharCount
                            let chunk = text.count <= remaining ? text : String(text.prefix(remaining))
                            self.aiReasoning.append(chunk)
                            self.aiReasoningCharCount += chunk.count
                        }
                    case .done:
                        self.isStreamingAI = false
                    case .error(let msg):
                        self.aiError = msg
                        self.isStreamingAI = false
                    }
                }
                if self.activeStreamID == streamID {
                    self.isStreamingAI = false
                }
            } catch {
                if !Task.isCancelled, self.activeStreamID == streamID {
                    self.aiError = error.localizedDescription
                }
                if self.activeStreamID == streamID {
                    self.isStreamingAI = false
                }
            }
        }
    }

    // MARK: - Speech Synthesis

    public func speakText(_ text: String, accent: String? = nil) {
        speechService.speak(
            text,
            voiceLanguage: accent,
            defaultEnglishVoice: settings.speechVoice,
            rate: settings.speechRate
        )
    }

    public func speakCurrentWord(accent: String? = nil) {
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesCurrent = trimmedInput.isEmpty || matchesCurrentLocalQuery(trimmedInput)

        let text: String
        if matchesCurrent, let local = localResponse {
            if let dictWord = local.dictionary?.entry.word, !dictWord.isEmpty {
                text = dictWord
            } else if local.route.isChinese {
                if let topReverse = local.reverseDictionary?.entries.first?.word, !topReverse.isEmpty {
                    text = topReverse
                } else if let englishFromAI = Self.extractPrimaryEnglishForSpeech(from: aiText) {
                    text = englishFromAI
                } else {
                    text = local.query
                }
            } else {
                text = local.query
            }
        } else {
            text = trimmedInput
        }

        speechService.speak(
            text,
            voiceLanguage: accent,
            defaultEnglishVoice: settings.speechVoice,
            rate: settings.speechRate
        )
    }

    private static func extractPrimaryEnglishForSpeech(from rawAI: String) -> String? {
        let trimmed = rawAI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let range = trimmed.range(of: #"\*\*([A-Za-z][A-Za-z0-9\s\-']+?)\*\*"#, options: .regularExpression) {
            let candidate = trimmed[range]
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                return candidate
            }
        }

        let cleaned = trimmed
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        var latin = 0
        var cjk = 0
        for scalar in cleaned.unicodeScalars {
            if (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) {
                latin += 1
            } else if (0x4E00...0x9FFF).contains(scalar.value) {
                cjk += 1
            }
        }
        if latin > 0 && latin > cjk * 2 {
            return String(cleaned.prefix(400))
        }
        return nil
    }

    // MARK: - VOCAB.md Inbox & Copy

    public func saveCurrentToVocabInbox() {
        guard let engine else {
            showToast("核心引擎未初始化", isError: true)
            return
        }
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesCurrentLocal = (trimmedInput.isEmpty && localResponse != nil)
            || matchesCurrentLocalQuery(trimmedInput)

        let term: String
        let meaning: String
        if matchesCurrentLocal {
            if let lemma = localResponse?.dictionary?.lemma, !lemma.isEmpty {
                term = lemma
            } else if let dictWord = localResponse?.dictionary?.matchedWord, !dictWord.isEmpty {
                term = dictWord
            } else if localResponse?.route.isChinese == true,
                      let topReverse = localResponse?.reverseDictionary?.entries.first?.word,
                      !topReverse.isEmpty {
                term = topReverse
            } else if let localQuery = localResponse?.query, !localQuery.isEmpty {
                term = localQuery
            } else {
                term = trimmedInput
            }

            if let firstConcise = localResponse?.dictionary?.primaryEntry.conciseTranslation.first,
               !firstConcise.isEmpty {
                meaning = firstConcise
            } else if localResponse?.route.isChinese == true,
                      let localQuery = localResponse?.query,
                      !localQuery.isEmpty,
                      term != localQuery {
                meaning = localQuery
            } else if !aiText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let firstLine = aiText
                    .split(separator: "\n")
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                    .first(where: { !$0.isEmpty }) ?? ""
                meaning = String(firstLine.prefix(60))
            } else {
                meaning = "待补充"
            }
        } else {
            term = trimmedInput
            meaning = "待补充"
        }

        guard !term.isEmpty else {
            showToast("当前没有可加入生词池的内容", isError: true)
            return
        }

        do {
            let res = try engine.addToVocabInbox(
                date: nil,
                source: sourceLabel.isEmpty ? "LexiSnap iOS" : sourceLabel,
                term: term,
                meaning: meaning
            )
            switch res.status {
            case .added:
                showToast(res.message, isError: false)
                if matchesCurrentLocal, let current = localResponse {
                    localResponse = current.withInInbox(true)
                }
                refreshStatuses()
            case .alreadyExists:
                showToast(res.message, isError: false)
                if matchesCurrentLocal, let current = localResponse, !current.vocab.inInbox {
                    localResponse = current.withInInbox(true)
                }
            case .fileNotFound, .sectionNotFound, .error:
                showToast(res.message, isError: true)
            }
        } catch {
            showToast("写入失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func bestCopyableResult() -> String {
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let useDisplayedResult = trimmedInput.isEmpty || matchesCurrentLocalQuery(trimmedInput)
        if useDisplayedResult, !aiText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return aiText
        } else if useDisplayedResult, let dict = localResponse?.dictionary {
            return "\(dict.primaryEntry.word)\n\(dict.primaryEntry.conciseTranslation.joined(separator: "\n"))"
        } else if useDisplayedResult, let rev = localResponse?.reverseDictionary, !rev.entries.isEmpty {
            return rev.entries
                .map { entry in
                    let firstDef = entry.conciseTranslation.first ?? entry.translation
                    return "\(entry.word)  \(firstDef)"
                }
                .joined(separator: "\n")
        } else if !trimmedInput.isEmpty {
            return trimmedInput
        } else {
            return localResponse?.query ?? ""
        }
    }

    public func copyBestResult() {
        let content = bestCopyableResult()
        guard !content.isEmpty else { return }
        UIPasteboard.general.string = content
        lastSeenPasteboardChangeCount = UIPasteboard.general.changeCount
        showToast("已复制到剪贴板", isError: false)
    }

    // MARK: - Settings, Upstream Models & Sandbox Imports

    public func refreshStatuses() {
        guard let engine else { return }
        if let ds = try? engine.dictionaryStatus() {
            dictionaryStatus = ds
        }
        if let vs = try? engine.vocabSummary() {
            vocabSummary = vs
        }
    }

    public func refreshHistory() {
        guard let engine else { return }
        if let items = try? engine.topHistory(limit: 12) {
            recentHistory = items
        }
    }

    public func invalidateConnectionTest() {
        connectionTestGeneration &+= 1
        isTestingConnection = false
        connectionTestMessage = nil
    }

    public func clearFetchedModels() {
        fetchModelsGeneration &+= 1
        isFetchingModels = false
        availableModels = []
        fetchModelsError = nil
    }

    public func fetchUpstreamModels(baseURL: String, apiKey: String, silentOnError: Bool = false) {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            if !silentOnError {
                fetchModelsError = "请先填写 Base URL"
            }
            return
        }
        fetchModelsGeneration &+= 1
        let gen = fetchModelsGeneration
        isFetchingModels = true
        fetchModelsError = nil

        Task {
            let result = await aiClient.fetchAvailableModels(baseURL: trimmedURL, apiKey: apiKey)
            guard self.fetchModelsGeneration == gen else { return }
            self.isFetchingModels = false
            switch result {
            case .success(let models):
                self.availableModels = models
                self.fetchModelsError = nil
            case .failure(let err):
                self.availableModels = []
                if !silentOnError {
                    self.fetchModelsError = err.localizedDescription
                }
            }
        }
    }

    public func testAIConnection(using draft: AppSettings? = nil) {
        guard let engine else {
            connectionTestMessage = "连接失败：核心引擎未初始化"
            return
        }
        connectionTestGeneration &+= 1
        let gen = connectionTestGeneration
        isTestingConnection = true
        connectionTestMessage = "正在测试网关连接（使用当前草稿，不会覆盖已保存设置）..."
        Task {
            let result = await aiClient.testConnection(engine: engine, draftSettings: draft)
            guard self.connectionTestGeneration == gen else { return }
            self.isTestingConnection = false
            switch result {
            case .success(let msg):
                self.connectionTestMessage = msg
            case .failure(let err):
                self.connectionTestMessage = "连接失败：\(err.localizedDescription)"
            }
        }
    }

    @discardableResult
    public func saveSettings(_ updated: AppSettings) -> Bool {
        guard let engine else { return false }
        do {
            try engine.saveSettings(updated)
            settings = updated
            refreshStatuses()
            return true
        } catch {
            showToast("保存失败：\(error.localizedDescription)", isError: true)
            return false
        }
    }

    @discardableResult
    public func saveAISettings(from draft: AppSettings) -> Bool {
        var merged = settings
        merged.apiBaseURL = draft.apiBaseURL
        merged.apiKey = draft.apiKey
        merged.model = draft.model
        merged.customPrompt = draft.customPrompt
        merged.autoStreamAIForWords = draft.autoStreamAIForWords
        merged.autoStreamAIForOCR = draft.autoStreamAIForOCR
        return saveSettings(merged)
    }

    @discardableResult
    public func saveSpeechSettings(voice: String, rate: Float) -> Bool {
        var merged = settings
        merged.speechVoice = voice
        merged.speechRate = rate
        return saveSettings(merged)
    }

    /// Safely copies an external SQLite dictionary to a unique versioned path inside the App sandbox
    /// (excluding from iCloud backup), validates SQLite header + Rust engine reload, and cleans up
    /// old imported copies only after verification succeeds.
    public func importDictionaryFile(from sourceURL: URL) async -> Result<String, Error> {
        isImportingDictionary = true
        defer { isImportingDictionary = false }

        let targetDir = LexiSnapEngineClient.defaultDataDirectory
        let uniqueName = "imported_stardict_\(UUID().uuidString).db"
        let destURL = targetDir.appendingPathComponent(uniqueName)

        let copyResult: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
            let accessed = sourceURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { sourceURL.stopAccessingSecurityScopedResource() }
            }
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.copyItem(at: sourceURL, to: destURL)

                // Verify SQLite 3 magic header ("SQLite format 3\0") before switching engine
                let handle = try FileHandle(forReadingFrom: destURL)
                defer { try? handle.close() }
                let header = try handle.read(upToCount: 16) ?? Data()
                let sqliteMagic = Data("SQLite format 3\0".utf8)
                guard header == sqliteMagic else {
                    try? fm.removeItem(at: destURL)
                    return .failure(LexiSnapBridgeError.coreError("所选文件不是有效的 SQLite 3 数据库"))
                }

                var mutableURL = destURL
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                try? mutableURL.setResourceValues(resourceValues)

                return .success(destURL)
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                return .failure(error)
            }
        }.value

        switch copyResult {
        case .success(let newURL):
            let previousSettings = settings
            var merged = settings
            merged.ecdictDBPath = newURL.path

            let saved = saveSettings(merged)
            let verified = saved
                && dictionaryStatus.available
                && dictionaryStatus.path == newURL.path
                && dictionaryStatus.entryCount > 0

            if verified {
                Self.cleanupImportedDictionaries(in: targetDir, keeping: newURL.lastPathComponent)
                return .success("已导入离线词典（共 \(dictionaryStatus.entryCount) 条）")
            } else {
                // Rollback to previous dictionary and remove broken copy
                _ = saveSettings(previousSettings)
                try? FileManager.default.removeItem(at: newURL)
                return .failure(LexiSnapBridgeError.coreError("词典校验失败（缺少 stardict 表或为空库），已自动保留原词典"))
            }
        case .failure(let err):
            return .failure(err)
        }
    }

    public func resetToBundledDictionary() -> Result<String, Error> {
        let dataDir = LexiSnapEngineClient.defaultDataDirectory
        // Remove all user-imported & legacy `stardict.db`/`ecdict.sqlite` files in sandbox dataDir
        // so Rust Core's `resolve_ecdict` falls back cleanly to the bundled sample DB.
        Self.cleanupImportedDictionaries(in: dataDir, keeping: nil)

        var merged = settings
        merged.ecdictDBPath = ""
        guard saveSettings(merged) else {
            return .failure(LexiSnapBridgeError.coreError("保存设置失败"))
        }

        // If ecdict_db_path was already "", Rust save_settings skips reloading ecdict;
        // force reload by pointing explicitly to bundled sample DB if still not on sample.
        if !dictionaryStatus.available || !dictionaryStatus.isSample,
           let bundled = Bundle.main.url(forResource: "sample_ecdict", withExtension: "sqlite") {
            merged.ecdictDBPath = bundled.path
            _ = saveSettings(merged)
            merged.ecdictDBPath = ""
            _ = saveSettings(merged)
        }

        if dictionaryStatus.available && dictionaryStatus.isSample {
            return .success("已恢复使用内置精简词典（共 \(dictionaryStatus.entryCount) 条）")
        }
        return .failure(LexiSnapBridgeError.coreError("未能加载内置示例词典，请重启 App 后重试"))
    }

    private static func cleanupImportedDictionaries(in dataDir: URL, keeping keptFileName: String?) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dataDir, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items {
            let name = item.lastPathComponent
            if name == keptFileName { continue }
            let isLegacyImported = (name == "stardict.db" || name == "ecdict.sqlite")
            let isVersionedImported = name.hasPrefix("imported_stardict_") && name.hasSuffix(".db")
            if isLegacyImported || isVersionedImported {
                try? fm.removeItem(at: item)
            }
        }
    }

    public func importVocabFile(from sourceURL: URL) -> Result<String, Error> {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        let destination = Self.documentsDirectory.appendingPathComponent("VOCAB.md")
        var backupURL: URL?

        do {
            let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
            if let fileSize = attrs[.size] as? NSNumber, fileSize.intValue > Self.maxVocabFileBytes {
                return .failure(LexiSnapBridgeError.coreError("VOCAB.md 文件过大（超过 10 MB 上限）"))
            }

            let data = try Data(contentsOf: sourceURL)
            guard data.count <= Self.maxVocabFileBytes else {
                return .failure(LexiSnapBridgeError.coreError("VOCAB.md 文件过大（超过 10 MB 上限）"))
            }
            guard String(data: data, encoding: .utf8) != nil else {
                return .failure(LexiSnapBridgeError.coreError("所选文件不是有效的 UTF-8 Markdown 文本"))
            }

            try fm.createDirectory(at: Self.documentsDirectory, withIntermediateDirectories: true)

            // Back up existing VOCAB.md before replacing so user data is never lost
            if fm.fileExists(atPath: destination.path) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMddHHmmss"
                let stamp = formatter.string(from: Date())
                let candidateBackup = Self.documentsDirectory.appendingPathComponent("VOCAB.md.bak-\(stamp)")
                try? fm.removeItem(at: candidateBackup)
                try fm.copyItem(at: destination, to: candidateBackup)
                backupURL = candidateBackup
            }

            try data.write(to: destination, options: .atomic)

            let previousSettings = settings
            var merged = settings
            merged.vocabFilePath = destination.path
            let saved = saveSettings(merged)
            if saved && vocabSummary.available {
                let backupNote = backupURL != nil ? "（原文件已自动备份）" : ""
                return .success("已导入 VOCAB.md\(backupNote)（排雷 \(vocabSummary.confusableCount) · 追踪 \(vocabSummary.trackedCount) · 生词池 \(vocabSummary.inboxCount)）")
            }

            // Rollback on failure
            if let backupURL, fm.fileExists(atPath: backupURL.path) {
                try? fm.removeItem(at: destination)
                try? fm.copyItem(at: backupURL, to: destination)
            }
            _ = saveSettings(previousSettings)
            return .failure(LexiSnapBridgeError.coreError("导入后无法解析 VOCAB.md，已保留原文件"))
        } catch {
            return .failure(error)
        }
    }

    public func createStarterVocabFile() -> Result<String, Error> {
        let destination = Self.documentsDirectory.appendingPathComponent("VOCAB.md")
        // Strictly aligned with `core/src/vocab.rs` section titles & 5-column inbox table
        let starter = """
        # 个人英语词库 (VOCAB.md)

        ## 形近词排雷对照表（个人高频阅读坑）

        | 单词 | 真实意思 | 易混淆词 | 一句话区分 | 状态 |
        | --- | --- | --- | --- | --- |

        ## 分层追踪词库

        ### ① 靠猜 / 易串义

        | 单词/短语 | 核心义 | 分类 | 备注 | 最近遇到 | 下次复习 |
        | --- | --- | --- | --- | --- | --- |

        ### ② 一眼看懂

        | 单词/短语 | 核心义 | 分类 | 备注 | 最近遇到 | 下次复习 |
        | --- | --- | --- | --- | --- | --- |

        ### ③ 能主动用

        | 单词/短语 | 核心义 | 分类 | 备注 | 最近遇到 | 下次复习 |
        | --- | --- | --- | --- | --- | --- |

        ### ④ 拼写熟练

        >

        ## 待消化生词池（截图 / 日常收集）

        | 收集日期 | 来源/场景 | 词汇或表达 | 语境中文意思 | 状态(待教/已转入主表) |
        | --- | --- | --- | --- | --- |
        """
        do {
            try FileManager.default.createDirectory(at: Self.documentsDirectory, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try starter.write(to: destination, atomically: true, encoding: .utf8)
            }
            var merged = settings
            merged.vocabFilePath = destination.path
            if saveSettings(merged) && vocabSummary.available {
                return .success("已创建并关联 Documents/VOCAB.md（可在「文件」App 中查看与导出）")
            }
            return .failure(LexiSnapBridgeError.coreError("创建成功但保存配置失败"))
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Helpers

    public func matchesCurrentLocalQuery(_ input: String? = nil) -> Bool {
        guard let local = localResponse else { return false }
        let trimmed = (input ?? queryText).trimmingCharacters(in: .whitespacesAndNewlines)
        if !lastSubmittedRawQuery.isEmpty,
           lastSubmittedRawQuery.caseInsensitiveCompare(trimmed) == .orderedSame {
            return true
        }
        return local.query.caseInsensitiveCompare(trimmed) == .orderedSame
    }

    private func resolveActiveQueryForAction() -> String {
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if matchesCurrentLocalQuery(trimmedInput), let local = localResponse {
            return local.query
        }
        return trimmedInput
    }

    private func canSendAIRequest(with settings: AppSettings) -> Bool {
        if !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        let rawBase = settings.apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty else { return false }
        let normalized = rawBase.contains("://") ? rawBase : "http://\(rawBase)"
        guard let host = URL(string: normalized)?.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host != "api.openai.com"
    }

    public func showToast(_ message: String, isError: Bool, duration: Duration = .seconds(2.4)) {
        toastTask?.cancel()
        toastMessage = message
        toastIsError = isError
        toastTask = Task {
            try? await Task.sleep(for: duration)
            if !Task.isCancelled {
                self.toastMessage = nil
            }
        }
    }
}
