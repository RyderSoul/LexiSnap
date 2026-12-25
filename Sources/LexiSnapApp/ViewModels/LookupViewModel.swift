import AppKit
import Foundation
import LexiSnapBridge
import SwiftUI

public enum OCRRunOutcome: Sendable {
    case recognized
    case cancelled
    case failed
}

@MainActor
public final class LookupViewModel: ObservableObject {
    public let engine: LexiSnapEngineClient
    public let updateService: UpdateService
    private let aiClient: AIStreamClient
    private let speechService: SpeechService
    private let ocrService: OCRService

    @Published public var queryText: String = ""
    @Published public var sourceApp: String = "LexiSnap"
    @Published public var localResponse: LocalLookupResponse?
    @Published public var selectedAIMode: AIMode = .explainWordPlain
    @Published public var aiText: String = ""
    @Published public var aiReasoning: String = ""
    @Published public var isStreamingAI: Bool = false
    @Published public var aiError: String?
    @Published public var isPinned: Bool = false {
        didSet {
            if isPinned != oldValue {
                onPinStateChanged?(isPinned)
            }
        }
    }
    @Published public var focusInputToken: UUID = UUID()
    @Published public var settingsOpenToken: UUID = UUID()
    @Published public var selectedSettingsTab: Int = 0

    public var onPinStateChanged: (@MainActor (Bool) -> Void)?
    public var onHotKeysChanged: (@MainActor (AppSettings) -> Void)?

    @Published public var toastMessage: String?
    @Published public var toastIsError: Bool = false
    @Published public var permissionNotice: String?
    @Published public var hotKeyWarnings: [String] = []
    @Published public var panelGlobalHotKeysActive: Bool = false

    @Published public var settings: AppSettings
    @Published public var dictionaryStatus: DictionaryStatus
    @Published public var vocabSummary: VocabSummary
    @Published public var connectionTestMessage: String?
    @Published public var isTestingConnection: Bool = false
    @Published public var availableModels: [String] = []
    @Published public var isFetchingModels: Bool = false
    @Published public var fetchModelsError: String?

    private var aiTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var activeStreamID: UInt64 = 0
    private var connectionTestGeneration: UInt64 = 0
    private var fetchModelsGeneration: UInt64 = 0
    private var lastSubmittedRawQuery: String = ""

    private static let maxAITextChars = 65_536
    private static let maxAIReasoningChars = 32_768

    public init(
        engine: LexiSnapEngineClient,
        aiClient: AIStreamClient = AIStreamClient(),
        speechService: SpeechService = SpeechService(),
        ocrService: OCRService = OCRService(),
        updateService: UpdateService = UpdateService()
    ) {
        self.engine = engine
        self.aiClient = aiClient
        self.speechService = speechService
        self.ocrService = ocrService
        self.updateService = updateService

        self.settings = (try? engine.getSettings()) ?? AppSettings()
        self.dictionaryStatus = (try? engine.dictionaryStatus()) ?? DictionaryStatus(
            available: false, path: "", entryCount: 0, isSample: true
        )
        self.vocabSummary = (try? engine.vocabSummary()) ?? VocabSummary(
            available: false, path: "", confusableCount: 0, trackedCount: 0,
            tier1Count: 0, tier2Count: 0, tier3Count: 0, tier4Count: 0, inboxCount: 0
        )
    }

    public func requestInputFocus() {
        focusInputToken = UUID()
    }

    public func notifySettingsOpened() {
        invalidateConnectionTest()
        settingsOpenToken = UUID()
        refreshStatuses()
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

    public func refreshStatuses() {
        if let ds = try? engine.dictionaryStatus() {
            dictionaryStatus = ds
        }
        if let vs = try? engine.vocabSummary() {
            vocabSummary = vs
        }
    }

    @discardableResult
    public func saveSettings(_ updated: AppSettings, showFloatingToast: Bool = true) -> Bool {
        do {
            try engine.saveSettings(updated)
            settings = updated
            refreshStatuses()
            if showFloatingToast {
                showToast("设置已保存", isError: false)
            }
            return true
        } catch {
            if showFloatingToast {
                showToast("保存失败：\(error.localizedDescription)", isError: true)
            }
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
        return saveSettings(merged, showFloatingToast: false)
    }

    @discardableResult
    public func saveDictionarySettings(from draft: AppSettings) -> Bool {
        var merged = settings
        merged.ecdictDBPath = draft.ecdictDBPath
        merged.speechVoice = draft.speechVoice
        merged.speechRate = draft.speechRate
        return saveSettings(merged, showFloatingToast: false)
    }

    @discardableResult
    public func saveDictionaryPath(_ path: String) -> Bool {
        var merged = settings
        merged.ecdictDBPath = path
        return saveSettings(merged, showFloatingToast: false)
    }

    @discardableResult
    public func saveVocabPath(_ path: String) -> Bool {
        var merged = settings
        merged.vocabFilePath = path
        return saveSettings(merged, showFloatingToast: false)
    }

    @discardableResult
    public func saveHotKeySettings(lookup: String, ocr: String, quickInput: String) -> Bool {
        var merged = settings
        merged.hotkeyLookup = lookup
        merged.hotkeyOCR = ocr
        merged.hotkeyQuickInput = quickInput
        let ok = saveSettings(merged, showFloatingToast: false)
        if ok {
            onHotKeysChanged?(merged)
        }
        return ok
    }

    public func testAIConnection(using draft: AppSettings? = nil) {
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

    public func performLookup(text: String, sourceApp: String? = nil, autoSendAI: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        queryText = trimmed
        if let sourceApp, !sourceApp.isEmpty {
            self.sourceApp = sourceApp
        }

        stopAIStream()
        aiText = ""
        aiReasoning = ""
        aiError = nil
        permissionNotice = nil

        guard !trimmed.isEmpty else {
            lastSubmittedRawQuery = ""
            localResponse = nil
            return
        }

        lastSubmittedRawQuery = trimmed

        do {
            let resp = try engine.lookupLocal(query: trimmed, sourceApp: self.sourceApp)
            localResponse = resp
            selectedAIMode = resp.route.defaultAIMode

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
                        aiError = "当前为长句/段落，需配置 AI API Key 后即可流式翻译与解释。"
                    }
                }
            }
        } catch {
            aiError = "查词失败：\(error.localizedDescription)"
        }
    }

    private func resolveActiveQueryForAction() -> String {
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if matchesCurrentLocalQuery(trimmedInput), let local = localResponse {
            return local.query
        }
        return trimmedInput
    }

    public func switchAIMode(_ mode: AIMode) {
        selectedAIMode = mode
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return }
        if !matchesCurrentLocalQuery(trimmedInput) {
            // User edited queryText without pressing Enter: refresh local lookup first so UI & AI stay in sync
            performLookup(text: trimmedInput, sourceApp: sourceApp, autoSendAI: false)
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
            performLookup(text: trimmedInput, sourceApp: sourceApp, autoSendAI: false)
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

    private func startAIStream(query: String, mode: AIMode) {
        stopAIStream()
        aiText = ""
        aiReasoning = ""
        aiError = nil

        let spec: AIRequestSpec
        do {
            spec = try engine.buildAIRequest(query: query, mode: mode, contextHint: sourceApp)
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
                        if self.aiText.count < Self.maxAITextChars {
                            let remaining = Self.maxAITextChars - self.aiText.count
                            self.aiText += String(text.prefix(remaining))
                        }
                    case .reasoning(let text):
                        if self.aiReasoning.count < Self.maxAIReasoningChars {
                            let remaining = Self.maxAIReasoningChars - self.aiReasoning.count
                            self.aiReasoning += String(text.prefix(remaining))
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
                // For Chinese -> English lookups, speak the top English translation/candidate!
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

        // 1. Dictionary-style Chinese->English output: `1. **adopt** · /.../`
        if let range = trimmed.range(of: #"\*\*([A-Za-z][A-Za-z0-9\s\-']+?)\*\*"#, options: .regularExpression) {
            let candidate = trimmed[range]
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                return candidate
            }
        }

        // 2. Pure English sentence translation (lines containing mostly ASCII letters)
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

    public func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

    public func runOCRCapture(onComplete: @escaping @MainActor (OCRRunOutcome) -> Void) {
        Task {
            do {
                let text = try await ocrService.captureAndRecognize()
                self.permissionNotice = nil
                // Respect privacy: OCR runs locally offline; only auto-send to AI if explicitly enabled in Settings.
                self.performLookup(
                    text: text,
                    sourceApp: "OCR 截图",
                    autoSendAI: self.settings.autoStreamAIForOCR
                )
                onComplete(.recognized)
            } catch OCRServiceError.cancelled, OCRServiceError.alreadyInProgress {
                onComplete(.cancelled)
            } catch let ocrErr as OCRServiceError {
                switch ocrErr {
                case .screenRecordingDenied, .noTextRecognized(screenRecordingGranted: false), .imageLoadFailed, .captureFailed:
                    self.permissionNotice = ocrErr.localizedDescription
                default:
                    break
                }
                self.showToast(ocrErr.localizedDescription, isError: true, duration: .seconds(4.0))
                onComplete(.failed)
            } catch {
                self.showToast(error.localizedDescription, isError: true, duration: .seconds(3.5))
                onComplete(.failed)
            }
        }
    }

    public func matchesCurrentLocalQuery(_ input: String? = nil) -> Bool {
        guard let local = localResponse else { return false }
        let trimmed = (input ?? queryText).trimmingCharacters(in: .whitespacesAndNewlines)
        if !lastSubmittedRawQuery.isEmpty,
           lastSubmittedRawQuery.caseInsensitiveCompare(trimmed) == .orderedSame {
            return true
        }
        return local.query.caseInsensitiveCompare(trimmed) == .orderedSame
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
        // Matches Rust Core: empty API key is allowed for local / custom non-OpenAI gateways
        // (e.g. localhost, 127.0.0.1, ::1, 0.0.0.0, *.local, LAN Ollama/vLLM, self-hosted proxies).
        return host != "api.openai.com"
    }

    public func saveCurrentToVocabInbox() {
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
                source: sourceApp.isEmpty ? "LexiSnap" : sourceApp,
                term: term,
                meaning: meaning
            )
            switch res.status {
            case .added:
                showToast(res.message, isError: false)
                // Update local state directly without re-calling lookupLocal (which would double-count history)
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

    public func copyBestResult() {
        let trimmedInput = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let useDisplayedResult = trimmedInput.isEmpty || matchesCurrentLocalQuery(trimmedInput)
        let content: String
        if useDisplayedResult, !aiText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            content = aiText
        } else if useDisplayedResult, let dict = localResponse?.dictionary {
            content = "\(dict.primaryEntry.word)\n\(dict.primaryEntry.conciseTranslation.joined(separator: "\n"))"
        } else if useDisplayedResult, let rev = localResponse?.reverseDictionary, !rev.entries.isEmpty {
            content = rev.entries
                .map { entry in
                    let firstDef = entry.conciseTranslation.first ?? entry.translation
                    return "\(entry.word)  \(firstDef)"
                }
                .joined(separator: "\n")
        } else if !trimmedInput.isEmpty {
            content = trimmedInput
        } else {
            content = localResponse?.query ?? ""
        }
        guard !content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        showToast("已复制到剪贴板", isError: false)
    }

    public func showToast(_ message: String, isError: Bool, duration: Duration = .seconds(2.5)) {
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
