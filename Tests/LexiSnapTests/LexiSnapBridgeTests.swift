import Foundation
import LexiSnapBridge
import XCTest

final class LexiSnapBridgeTests: XCTestCase {
    private var tempDir: URL!
    private var defaultTestVocabURL: URL!
    private var sampleDBURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/sample_ecdict.sqlite")
    }

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexisnap_swift_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Ensure no test ever touches or reads the real personal VOCAB.md
        defaultTestVocabURL = tempDir.appendingPathComponent("isolated_default_vocab.md")
        var isolatedSettings = AppSettings()
        isolatedSettings.vocabFilePath = defaultTestVocabURL.path
        let settingsData = try JSONEncoder().encode(isolatedSettings)
        try settingsData.write(to: tempDir.appendingPathComponent("settings.json"), options: .atomic)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private let fixtureVocabMarkdown = """
    # 个人词库与词汇量看板（VOCAB）

    ## 形近词排雷对照表（个人高频阅读坑）

    | 容易看混的词 | 真实意思 | 你容易串成的词 | 一句话区分 | 状态(排雷中/已攻克) |
    | --- | --- | --- | --- | --- |
    | `adopt` | 采纳 / 选用 | `adapt`（适应/适配） | 中间 **`o`** 想 **Option** = **选用/采纳** | 排雷中 |
    | `efficient` | 高效的（省电/省力） | `effective`（有效的） | 苹果发布会夸芯片省电快用 `efficient` | 复测1次通过 |

    ---

    ## 分层追踪词库

    ### ① 靠猜 / 易串义（优先排雷与激活）

    | 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 / 卡点 | 最近出现 | 下次复现 |
    | --- | --- | --- | --- | --- | --- |
    | `adopt` | 采纳 / 选用 | 外企/文档 | 与 `adapt` 猜反 | 2026-12-24 | 2026-12-25 |

    ### ② 一眼看懂（已验证认识）

    | 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
    | --- | --- | --- | --- | --- | --- |
    | `affect / effect` | 影响（动）/ 效果（名） | 外企/文档 | Action vs End | 2026-12-24 | 2026-12-27 |

    ### ③ 能主动用

    | 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
    | --- | --- | --- | --- | --- | --- |
    | `battery life` | 电池续航 | 数码 | 主动完整用出 | 2026-12-24 | 2026-12-27 |

    ### ④ 拼写熟练（高频稳固主动词）

    > 已在多次实战中零提示准确拼写与运用（2 个）：
    > `want`、`need`

    ---

    ## 待消化生词池（截图 / 日常收集）

    | 收集日期 | 来源/场景 | 词汇或表达 | 语境中文意思 | 状态(待教/已转入主表) |
    | --- | --- | --- | --- | --- |
    """

    func testEcdictLookupLemmatizationAndSpeed() throws {
        let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)

        let status = try engine.dictionaryStatus()
        XCTAssertTrue(status.available)
        XCTAssertGreaterThan(status.entryCount, 50)

        // Exact + exchange 0:lemma
        let rAdopted = try engine.lookupLocal(query: "adopted", sourceApp: "Safari")
        XCTAssertEqual(rAdopted.route.kind, .localThenAi)
        XCTAssertEqual(rAdopted.dictionary?.matchedWord, "adopted")
        XCTAssertEqual(rAdopted.dictionary?.lemma, "adopt")
        XCTAssertEqual(rAdopted.dictionary?.baseEntry?.word, "adopt")
        XCTAssertTrue(rAdopted.dictionary?.baseEntry?.oxford ?? false)
        XCTAssertLessThan(rAdopted.dictionary?.elapsedMicros ?? 99_999, 5_000)

        // Local inInbox helper must not alter lookupCount
        let marked = rAdopted.withInInbox(true)
        XCTAssertTrue(marked.vocab.inInbox)
        XCTAssertEqual(marked.lookupCount, rAdopted.lookupCount)

        // Adverb lemmatization
        let rEfficiently = try engine.lookupLocal(query: "efficiently", sourceApp: "Safari")
        XCTAssertEqual(rEfficiently.dictionary?.matchedWord, "efficient")
        XCTAssertEqual(rEfficiently.dictionary?.lemma, "efficient")

        // Irregular plural lemmatization
        let rChildren = try engine.lookupLocal(query: "children", sourceApp: "Safari")
        XCTAssertEqual(rChildren.dictionary?.matchedWord, "child")
    }

    func testDualLayerRoutingAndEdgeCases() throws {
        let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)

        let word = try engine.lookupLocal(query: "battery life", sourceApp: "Safari")
        XCTAssertEqual(word.route.kind, .localThenAi)
        XCTAssertEqual(word.route.defaultAIMode, .explainWordPlain)

        // Edge case: "exceptional" contains "exception" but must route as a word, not an error!
        let exceptional = try engine.lookupLocal(query: "exceptional", sourceApp: "Safari")
        XCTAssertEqual(exceptional.route.kind, .localThenAi)
        XCTAssertEqual(exceptional.route.defaultAIMode, .explainWordPlain)

        // Edge case: trailing punctuation "adopted,"
        let adoptedComma = try engine.lookupLocal(query: "adopted,", sourceApp: "Safari")
        XCTAssertEqual(adoptedComma.route.kind, .localThenAi)
        XCTAssertEqual(adoptedComma.dictionary?.lemma, "adopt")

        // Edge case: smart quotes “adopt”
        let smartQuoted = try engine.lookupLocal(query: "“adopt”", sourceApp: "Safari")
        XCTAssertEqual(smartQuoted.route.kind, .localThenAi)
        XCTAssertEqual(smartQuoted.dictionary?.matchedWord, "adopt")

        let sentence = try engine.lookupLocal(
            query: "We decided to adopt Rust for the shared core so multiple platforms stay fast.",
            sourceApp: "Cursor"
        )
        XCTAssertEqual(sentence.route.kind, .aiDirect)
        XCTAssertEqual(sentence.route.defaultAIMode, .translate)
        XCTAssertNil(sentence.dictionary)

        let err = try engine.lookupLocal(
            query: "Error: ECONNREFUSED 127.0.0.1:8080 at src/net.rs:88",
            sourceApp: "Terminal"
        )
        XCTAssertEqual(err.route.kind, .aiDirect)
        XCTAssertEqual(err.route.defaultAIMode, .explainError)

        let zhSentence = try engine.lookupLocal(query: "帮我翻译一下这句话", sourceApp: "Slack")
        XCTAssertEqual(zhSentence.route.kind, .aiDirect)
        XCTAssertEqual(zhSentence.route.defaultAIMode, .translate)
        XCTAssertTrue(zhSentence.route.isChinese)

        // Short Chinese term routes to LocalThenAi with instant offline reverse ECDICT results
        let zhWord = try engine.lookupLocal(query: "采纳", sourceApp: "Slack")
        XCTAssertEqual(zhWord.route.kind, .localThenAi)
        XCTAssertEqual(zhWord.route.defaultAIMode, .explainWordPlain)
        XCTAssertTrue(zhWord.route.isChinese)
        XCTAssertEqual(zhWord.reverseDictionary?.entries.first?.word, "adopt")

        let zhPhrase = try engine.lookupLocal(query: "电池续航", sourceApp: "Safari")
        XCTAssertEqual(zhPhrase.route.kind, .localThenAi)
        XCTAssertEqual(zhPhrase.reverseDictionary?.entries.first?.word, "battery life")
    }

    func testVocabLoopSafeAppendInTempCopyAndGracefulMissingFile() throws {
        let tempVocabURL = tempDir.appendingPathComponent("VOCAB.md")
        try (fixtureVocabMarkdown + "\n").write(to: tempVocabURL, atomically: true, encoding: .utf8)

        let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)
        var settings = try engine.getSettings()
        settings.vocabFilePath = tempVocabURL.path
        try engine.saveSettings(settings)

        // Summary matches fixture
        let summary = try engine.vocabSummary()
        XCTAssertTrue(summary.available)
        XCTAssertEqual(summary.confusableCount, 2)
        XCTAssertEqual(summary.tier1Count, 1)
        XCTAssertEqual(summary.tier2Count, 1)
        XCTAssertEqual(summary.tier3Count, 1)
        XCTAssertEqual(summary.tier4Count, 2)

        // Lookup inflected word triggers lemma confusable & Tier ①
        let lookup = try engine.lookupLocal(query: "adopted", sourceApp: "Safari")
        XCTAssertEqual(lookup.vocab.confusable?.word, "adopt")
        XCTAssertEqual(lookup.vocab.tracked?.tier, .guessing)

        // Slash-separated entry matches `effect`
        let effectLookup = try engine.lookupLocal(query: "effect", sourceApp: "Safari")
        XCTAssertEqual(effectLookup.vocab.tracked?.tier, .recognize)

        // Tier ④ inline list matches `want`
        let wantLookup = try engine.lookupLocal(query: "want", sourceApp: "Safari")
        XCTAssertEqual(wantLookup.vocab.tracked?.tier, .mastered)

        // Safe append to inbox table
        let add1 = try engine.addToVocabInbox(
            date: "2026-12-25",
            source: "Safari",
            term: "resilient",
            meaning: "有韧性的"
        )
        XCTAssertEqual(add1.status, .added)

        let updatedContent = try String(contentsOf: tempVocabURL, encoding: .utf8)
        XCTAssertEqual(
            updatedContent,
            fixtureVocabMarkdown + "\n| 2026-12-25 | Safari | resilient | 有韧性的 | 待教 |\n"
        )

        // Duplicate prevented
        let add2 = try engine.addToVocabInbox(
            date: "2026-12-25",
            source: "Safari",
            term: "resilient",
            meaning: "有韧性的"
        )
        XCTAssertEqual(add2.status, .alreadyExists)

        // Missing file degrades gracefully
        settings.vocabFilePath = tempDir.appendingPathComponent("DOES_NOT_EXIST.md").path
        try engine.saveSettings(settings)
        let missingLookup = try engine.lookupLocal(query: "adopt", sourceApp: "Safari")
        XCTAssertFalse(missingLookup.vocab.vocabFileAvailable)
        XCTAssertNil(missingLookup.vocab.confusable)
    }

    func testVocabPlaceholderRowDoesNotInflateCounts() throws {
        let placeholderVocab = """
        # 个人词库与词汇量看板（VOCAB）

        ## 形近词排雷对照表（个人高频阅读坑）

        | 容易看混的词 | 真实意思 | 你容易串成的词 | 一句话区分 | 状态(排雷中/已攻克) |
        | --- | --- | --- | --- | --- |
        | `adopt` | 采纳 / 选用 | `adapt`（适应/适配） | 中间 **`o`** 想 **Option** | 排雷中 |

        ---

        ## 分层追踪词库

        ### ① 靠猜 / 易串义（优先排雷与激活）

        | 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 / 卡点 | 最近出现 | 下次复现 |
        | --- | --- | --- | --- | --- | --- |
        | （当前已清零） | — | — | — | — | — |

        ### ② 一眼看懂（已验证认识）

        | 单词 / 短语 | 核心中文意思 | 场景分类 | 备注 | 最近出现 | 下次复现 |
        | --- | --- | --- | --- | --- | --- |
        | `affect / effect` | 影响（动）/ 效果（名） | 外企/文档 | Action vs End | 2026-12-24 | 2026-12-27 |

        ---

        ## 待消化生词池（截图 / 日常收集）

        | 收集日期 | 来源/场景 | 词汇或表达 | 语境中文意思 | 状态(待教/已转入主表) |
        | --- | --- | --- | --- | --- |
        """

        let vocabURL = tempDir.appendingPathComponent("VOCAB_placeholder.md")
        try placeholderVocab.write(to: vocabURL, atomically: true, encoding: .utf8)

        let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)
        var settings = try engine.getSettings()
        settings.vocabFilePath = vocabURL.path
        try engine.saveSettings(settings)

        let summary = try engine.vocabSummary()
        XCTAssertTrue(summary.available)
        XCTAssertEqual(summary.tier1Count, 0)
        XCTAssertEqual(summary.tier2Count, 1)
        XCTAssertEqual(summary.trackedCount, 1)
    }

    func testRustSseParserOverFFIAndFeedBytesEdgeCases() throws {
        // 1. Standard chunked SSE over feed()
        let parser = try RustSseParser()
        let e1 = try parser.feed("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"con")
        XCTAssertEqual(e1, [.delta("你好")])

        let e2 = try parser.feed("tent\":\"世界\"}}]}\ndata: [DONE]\n")
        XCTAssertEqual(e2, [.delta("世界"), .done])

        // 2. Multi-byte UTF-8 ("采" = 0xE9 0x87 0x87) split mid-codepoint across two feedBytes() calls
        let byteParser = try RustSseParser()
        let fullPayload = Data("data: {\"choices\":[{\"delta\":{\"content\":\"采纳\"}}]}\n".utf8)
        let caiBytes = Data("采".utf8)
        let caiRange = try XCTUnwrap(fullPayload.range(of: caiBytes))
        let splitIdx = caiRange.lowerBound + 1 // splits inside the 3-byte UTF-8 sequence for "采"

        let part1 = fullPayload.subdata(in: 0..<splitIdx)
        let part2 = fullPayload.subdata(in: splitIdx..<fullPayload.count)

        let ev1 = try byteParser.feedBytes(part1)
        XCTAssertTrue(ev1.isEmpty)
        let ev2 = try byteParser.feedBytes(part2)
        XCTAssertEqual(ev2, [.delta("采纳")])

        // 3. Normal chunk containing `"error": null` must NOT abort stream
        let nullErrParser = try RustSseParser()
        let nullErrChunk = Data("data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}],\"error\":null}\n".utf8)
        let evNullErr = try nullErrParser.feedBytes(nullErrChunk)
        XCTAssertEqual(evNullErr, [.delta("Hi")])

        // 4. Pretty-printed multi-line JSON error body (e.g. HTTP 401/429) must parse to .error
        let multiLineErrParser = try RustSseParser()
        let errBody = Data("""
        {
          "error": {
            "message": "Invalid API key provided",
            "type": "invalid_request_error"
          }
        }
        """.utf8)
        let errEvents = try multiLineErrParser.feedBytes(errBody) + multiLineErrParser.finish()
        XCTAssertEqual(errEvents, [.error("Invalid API key provided")])
    }

    func testSettingsAndHistoryPersistenceAcrossRestarts() throws {
        do {
            let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)
            var settings = try engine.getSettings()
            settings.apiBaseURL = "https://custom.gateway/v1"
            settings.apiKey = "sk-test-123"
            settings.model = "deepseek-chat"
            settings.vocabFilePath = tempDir.appendingPathComponent("missing.md").path
            try engine.saveSettings(settings)

            let r1 = try engine.lookupLocal(query: "adopt", sourceApp: "Safari")
            let r2 = try engine.lookupLocal(query: "adopted", sourceApp: "Safari")
            XCTAssertEqual(r1.lookupCount, 1)
            XCTAssertEqual(r2.lookupCount, 2) // canonical lemma `adopt` increments the same counter

            let req = try engine.buildAIRequest(query: "adopt", mode: .explainWordPlain, contextHint: "Safari")
            XCTAssertEqual(req.url, "https://custom.gateway/v1/chat/completions")
            XCTAssertTrue(req.bodyJSON.contains("deepseek-chat"))
        }

        // Re-open engine from same dataDir to verify persistence
        let engine2 = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)
        let reloaded = try engine2.getSettings()
        XCTAssertEqual(reloaded.apiBaseURL, "https://custom.gateway/v1")
        XCTAssertEqual(reloaded.model, "deepseek-chat")

        let history = try engine2.topHistory(limit: 5)
        XCTAssertEqual(history.first?.term, "adopt")
        XCTAssertEqual(history.first?.count, 2)
    }

    func testAIStreamClientTestConnectionRejectsNonSSE200AndHandlesValidSSE() async throws {
        let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)
        var settings = try engine.getSettings()
        settings.apiBaseURL = "https://mock.lexisnap.local/v1"
        settings.apiKey = "sk-mock"
        settings.model = "mock-model"
        try engine.saveSettings(settings)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSSEURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = AIStreamClient(session: session)

        // 1. HTTP 200 with HTML body must fail testConnection
        MockSSEURLProtocol.setResponse(statusCode: 200, chunks: [Data("<html><body>Not an API</body></html>".utf8)])
        let htmlResult = await client.testConnection(engine: engine)
        switch htmlResult {
        case .success(let msg):
            XCTFail("Expected HTML 200 response to fail testConnection, got success: \(msg)")
        case .failure:
            break
        }

        // 2. HTTP 200 with empty body must fail testConnection
        MockSSEURLProtocol.setResponse(statusCode: 200, chunks: [])
        let emptyResult = await client.testConnection(engine: engine)
        switch emptyResult {
        case .success(let msg):
            XCTFail("Expected empty 200 response to fail testConnection, got success: \(msg)")
        case .failure:
            break
        }

        // 3. HTTP 200 with valid SSE delta (split mid-UTF-8 char) must succeed
        let ssePayload = Data("data: {\"choices\":[{\"delta\":{\"content\":\"采纳测试\"}}]}\ndata: [DONE]\n".utf8)
        let caiBytes = Data("采".utf8)
        let caiRange = try XCTUnwrap(ssePayload.range(of: caiBytes))
        let splitAt = caiRange.lowerBound + 1
        MockSSEURLProtocol.setResponse(
            statusCode: 200,
            chunks: [ssePayload.subdata(in: 0..<splitAt), ssePayload.subdata(in: splitAt..<ssePayload.count)]
        )
        let validResult = await client.testConnection(engine: engine)
        switch validResult {
        case .success(let msg):
            XCTAssertTrue(msg.contains("采纳测试"), "Unexpected success message: \(msg)")
        case .failure(let err):
            XCTFail("Expected valid SSE stream to succeed, got error: \(err)")
        }

        // 4. HTTP 401 with pretty-printed multi-line JSON error must extract error message
        let errJSON = Data("{\n  \"error\": {\n    \"message\": \"Bad mock key\"\n  }\n}".utf8)
        MockSSEURLProtocol.setResponse(statusCode: 401, chunks: [errJSON])
        let authResult = await client.testConnection(engine: engine)
        switch authResult {
        case .success(let msg):
            XCTFail("Expected 401 to fail, got: \(msg)")
        case .failure(let err):
            XCTAssertTrue(err.localizedDescription.contains("Bad mock key"), "Got: \(err.localizedDescription)")
        }

        // 5. Real stream(spec:) must reject empty `[DONE]` and malformed JSON frames
        MockSSEURLProtocol.setResponse(statusCode: 200, chunks: [Data("data: [DONE]\n".utf8)])
        let spec = try engine.buildAIRequest(query: "Hello", mode: .translate)
        do {
            for try await _ in client.stream(spec: spec) {}
            XCTFail("Expected empty [DONE] stream to throw")
        } catch {
            // Expected
        }

        MockSSEURLProtocol.setResponse(statusCode: 200, chunks: [Data("data: {broken_json\n\ndata: [DONE]\n".utf8)])
        do {
            for try await _ in client.stream(spec: spec) {}
            XCTFail("Expected malformed SSE JSON stream to throw")
        } catch {
            // Expected
        }
    }

    func testEphemeralDraftSettingsAndChineseVocabAndShortErrors() async throws {
        let engine = try LexiSnapEngineClient(dataDir: tempDir, bundledSampleDB: sampleDBURL)
        var saved = try engine.getSettings()
        XCTAssertFalse(saved.autoStreamAIForOCR)
        saved.apiBaseURL = "https://gateway-a.example/v1"
        saved.apiKey = "sk-key-a"
        saved.model = "model-a"
        try engine.saveSettings(saved)

        // Ephemeral draft for Gateway B must NOT overwrite Gateway A in engine settings
        var draftB = saved
        draftB.apiBaseURL = "https://gateway-b.example/v1"
        draftB.apiKey = "sk-key-b"
        draftB.model = "model-b"

        let draftSpec = try engine.buildAIRequest(
            query: "Hello",
            mode: .translate,
            settingsOverride: draftB
        )
        XCTAssertEqual(draftSpec.url, "https://gateway-b.example/v1/chat/completions")
        XCTAssertTrue(draftSpec.bodyJSON.contains("model-b"))
        XCTAssertTrue(draftSpec.headers.contains(["Authorization", "Bearer sk-key-b"]))

        let stillSaved = try engine.getSettings()
        XCTAssertEqual(stillSaved.apiBaseURL, "https://gateway-a.example/v1")
        XCTAssertEqual(stillSaved.apiKey, "sk-key-a")

        // Short error phrases route to ExplainError
        let errRoute = try engine.lookupLocal(query: "permission denied", sourceApp: "Terminal")
        XCTAssertEqual(errRoute.route.kind, .aiDirect)
        XCTAssertEqual(errRoute.route.defaultAIMode, .explainError)

        // Pure-Chinese term saves once and deduplicates cleanly
        let tempVocabURL = tempDir.appendingPathComponent("VOCAB_CN.md")
        try (fixtureVocabMarkdown + "\n").write(to: tempVocabURL, atomically: true, encoding: .utf8)
        saved.vocabFilePath = tempVocabURL.path
        try engine.saveSettings(saved)

        let cn1 = try engine.addToVocabInbox(date: "2026-12-25", source: "Safari", term: "电池续航", meaning: "battery life")
        XCTAssertEqual(cn1.status, .added)
        let cn2 = try engine.addToVocabInbox(date: "2026-12-25", source: "Safari", term: "电池续航", meaning: "battery life")
        XCTAssertEqual(cn2.status, .alreadyExists)
        let summary = try engine.vocabSummary()
        XCTAssertEqual(summary.inboxCount, 1)
    }

    func testFetchAvailableModelsNormalizationAndParsing() async throws {
        XCTAssertEqual(
            AIStreamClient.normalizeModelsURL("https://gateway.example.com"),
            "https://gateway.example.com/v1/models"
        )
        XCTAssertEqual(
            AIStreamClient.normalizeModelsURL("https://api.openai.com/v1/"),
            "https://api.openai.com/v1/models"
        )
        XCTAssertEqual(
            AIStreamClient.normalizeModelsURL("https://gateway.example.com/v1/chat/completions"),
            "https://gateway.example.com/v1/models"
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSSEURLProtocol.self]
        let client = AIStreamClient(session: URLSession(configuration: config))

        let modelsJSON = Data("""
        {"object":"list","data":[{"id":"deepseek-chat"},{"id":"gpt-4o-mini"},{"id":"deepseek-chat"}]}
        """.utf8)
        MockSSEURLProtocol.setResponse(statusCode: 200, chunks: [modelsJSON])

        let res = await client.fetchAvailableModels(baseURL: "https://gateway.example.com", apiKey: "sk-test")
        switch res {
        case .success(let models):
            XCTAssertEqual(models, ["deepseek-chat", "gpt-4o-mini"])
        case .failure(let err):
            XCTFail("Expected models list, got error: \(err)")
        }
    }
}

private final class MockSSEURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var statusCode: Int = 200
    private nonisolated(unsafe) static var chunks: [Data] = []

    static func setResponse(statusCode: Int, chunks: [Data]) {
        lock.lock()
        defer { lock.unlock() }
        self.statusCode = statusCode
        self.chunks = chunks
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let code = Self.statusCode
        let dataChunks = Self.chunks
        Self.lock.unlock()

        let url = request.url ?? URL(string: "https://mock.lexisnap.local/v1/chat/completions")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: code,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in dataChunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
