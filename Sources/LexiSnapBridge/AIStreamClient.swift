import CLexiSnapCore
import Foundation

/// Swift wrapper around Rust Core's incremental OpenAI SSE parser.
public final class RustSseParser: @unchecked Sendable {
    private let handle: OpaquePointer
    private let decoder = JSONDecoder()

    public init() throws {
        guard let h = lexisnap_sse_parser_new() else {
            throw LexiSnapBridgeError.engineInitFailed
        }
        self.handle = h
    }

    deinit {
        lexisnap_sse_parser_free(handle)
    }

    private func decodeEvents(_ rawPtr: UnsafeMutablePointer<CChar>?) throws -> [SseEvent] {
        guard let rawPtr else {
            throw LexiSnapBridgeError.nullResponse
        }
        defer { lexisnap_string_free(rawPtr) }

        let jsonStr = String(cString: rawPtr)
        guard let data = jsonStr.data(using: .utf8) else {
            throw LexiSnapBridgeError.invalidUTF8
        }
        let envelope = try decoder.decode(FfiEnvelope<[SseEvent]>.self, from: data)
        if envelope.ok, let events = envelope.data {
            return events
        }
        throw LexiSnapBridgeError.coreError(envelope.error ?? "SSE parser error")
    }

    public func feed(_ chunk: String) throws -> [SseEvent] {
        let ptr = chunk.withCString { cPtr in
            lexisnap_sse_parser_feed(handle, cPtr)
        }
        return try decodeEvents(ptr)
    }

    public func feedBytes(_ data: Data) throws -> [SseEvent] {
        guard !data.isEmpty else { return [] }
        let ptr: UnsafeMutablePointer<CChar>? = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return nil
            }
            return lexisnap_sse_parser_feed_bytes(handle, base, rawBuf.count)
        }
        return try decodeEvents(ptr)
    }

    public func finish() throws -> [SseEvent] {
        let ptr = lexisnap_sse_parser_finish(handle)
        return try decodeEvents(ptr)
    }
}

/// Native macOS URLSession transport paired with Rust Core's protocol builder & SSE parser.
/// Automatically respects macOS system proxies (e.g. Surge/Clash) and Apple TLS trust store.
public struct AIStreamClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func stream(spec: AIRequestSpec) -> AsyncThrowingStream<SseEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = URL(string: spec.url) else {
                        throw LexiSnapBridgeError.coreError("无效的 AI 网关地址：\(spec.url)")
                    }
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 45
                    for pair in spec.headers where pair.count == 2 {
                        request.setValue(pair[1], forHTTPHeaderField: pair[0])
                    }
                    request.httpBody = spec.bodyJSON.data(using: .utf8)

                    let (bytes, response) = try await session.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw LexiSnapBridgeError.coreError("收到无效的 HTTP 响应")
                    }

                    let parser = try RustSseParser()

                    if !(200...299).contains(httpResponse.statusCode) {
                        var errorBytes = Data()
                        for try await byte in bytes {
                            errorBytes.append(byte)
                            if errorBytes.count > 16_384 { break }
                        }
                        let parsed = (try? parser.feedBytes(errorBytes)) ?? []
                        let trailing = (try? parser.finish()) ?? []
                        if case let .error(msg)? = (parsed + trailing).first(where: {
                            if case .error = $0 { return true }
                            return false
                        }) {
                            throw LexiSnapBridgeError.httpError(httpResponse.statusCode, msg)
                        }
                        let bodyStr = String(decoding: errorBytes, as: UTF8.self)
                        let snippet = bodyStr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)
                        throw LexiSnapBridgeError.httpError(
                            httpResponse.statusCode,
                            snippet.isEmpty ? "请求被拒绝" : String(snippet)
                        )
                    }

                    // Stream raw UTF-8 bytes in newline- or 4KB-bounded chunks directly into Rust SseParser
                    // so multi-byte UTF-8 sequences split across chunks are never dropped.
                    var chunkBuffer = Data()
                    chunkBuffer.reserveCapacity(4096)
                    var receivedValidContent = false
                    var sawDone = false

                    for try await byte in bytes {
                        if Task.isCancelled {
                            continuation.finish()
                            return
                        }
                        chunkBuffer.append(byte)
                        if byte == 0x0A || chunkBuffer.count >= 4096 {
                            let events = try parser.feedBytes(chunkBuffer)
                            chunkBuffer.removeAll(keepingCapacity: true)
                            for event in events {
                                switch event {
                                case .delta, .reasoning:
                                    receivedValidContent = true
                                    continuation.yield(event)
                                case .done:
                                    sawDone = true
                                    if !receivedValidContent {
                                        throw LexiSnapBridgeError.coreError("网关返回了空响应（未包含模型输出内容）")
                                    }
                                    continuation.yield(event)
                                    continuation.finish()
                                    return
                                case .error(let msg):
                                    throw LexiSnapBridgeError.coreError(msg)
                                }
                            }
                        }
                    }

                    if !chunkBuffer.isEmpty {
                        for event in try parser.feedBytes(chunkBuffer) {
                            switch event {
                            case .delta, .reasoning:
                                receivedValidContent = true
                                continuation.yield(event)
                            case .done:
                                sawDone = true
                                if !receivedValidContent {
                                    throw LexiSnapBridgeError.coreError("网关返回了空响应（未包含模型输出内容）")
                                }
                                continuation.yield(event)
                                continuation.finish()
                                return
                            case .error(let msg):
                                throw LexiSnapBridgeError.coreError(msg)
                            }
                        }
                    }
                    for event in try parser.finish() {
                        switch event {
                        case .delta, .reasoning:
                            receivedValidContent = true
                            continuation.yield(event)
                        case .done:
                            sawDone = true
                            continuation.yield(event)
                        case .error(let msg):
                            throw LexiSnapBridgeError.coreError(msg)
                        }
                    }
                    if !receivedValidContent && !sawDone {
                        throw LexiSnapBridgeError.coreError(
                            "网关返回 HTTP 200 但未包含有效 SSE 流事件，请检查 Base URL 是否为兼容的 OpenAI Chat Completions 接口。"
                        )
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    public func testConnection(
        engine: LexiSnapEngineClient,
        draftSettings: AppSettings? = nil
    ) async -> Result<String, Error> {
        do {
            let spec = try engine.buildAIRequest(
                query: "Hello",
                mode: .translate,
                contextHint: nil,
                settingsOverride: draftSettings
            )
            var output = ""
            var reasoning = ""
            for try await event in stream(spec: spec) {
                switch event {
                case .delta(let text):
                    output += text
                    if output.count >= 40 {
                        return .success("连接成功：\(output)...")
                    }
                case .reasoning(let text):
                    reasoning += text
                    if reasoning.count >= 60 {
                        return .success("连接成功（收到推理流）")
                    }
                case .done:
                    break
                case .error(let msg):
                    return .failure(LexiSnapBridgeError.coreError(msg))
                }
            }
            if !output.isEmpty {
                return .success("连接成功：\(output)")
            }
            if !reasoning.isEmpty {
                return .success("连接成功（网关已返回推理流）")
            }
            return .failure(
                LexiSnapBridgeError.coreError("网关未返回有效模型输出内容，请检查模型名称与 Base URL。")
            )
        } catch {
            return .failure(error)
        }
    }

    /// Normalizes a user-provided OpenAI-compatible Base URL to its `/models` discovery endpoint.
    public static func normalizeModelsURL(_ rawBaseURL: String) -> String {
        let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "https://api.openai.com/v1/models"
        }

        let withScheme: String
        if trimmed.contains("://") {
            withScheme = trimmed
        } else {
            let lower = trimmed.lowercased()
            let isLocal = lower.hasPrefix("localhost")
                || lower.hasPrefix("127.0.0.1")
                || lower.hasPrefix("0.0.0.0")
                || lower.hasPrefix("[::1]")
                || lower.hasPrefix("::1")
            withScheme = (isLocal ? "http://" : "https://") + trimmed
        }

        let suffixIdx = withScheme.firstIndex(where: { $0 == "?" || $0 == "#" })
        let basePart = suffixIdx.map { String(withScheme[..<$0]) } ?? withScheme
        let suffix = suffixIdx.map { String(withScheme[$0...]) } ?? ""

        var cleaned = basePart
        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        if cleaned.hasSuffix("/chat/completions") {
            cleaned = String(cleaned.dropLast("/chat/completions".count))
        }
        if cleaned.hasSuffix("/models") {
            return cleaned + suffix
        }

        if let schemeRange = cleaned.range(of: "://") {
            let afterScheme = cleaned[schemeRange.upperBound...]
            if !afterScheme.contains("/") {
                return "\(cleaned)/v1/models\(suffix)"
            }
        }
        return "\(cleaned)/models\(suffix)"
    }

    /// Fetches available model IDs from an OpenAI-compatible `/v1/models` endpoint (also supports Ollama's `models` array).
    public func fetchAvailableModels(baseURL: String, apiKey: String) async -> Result<[String], Error> {
        let urlString = Self.normalizeModelsURL(baseURL)
        guard let url = URL(string: urlString) else {
            return .failure(LexiSnapBridgeError.coreError("无效的网关地址：\(urlString)"))
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanKey.lowercased().hasPrefix("bearer ") {
            cleanKey = String(cleanKey.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        if !cleanKey.isEmpty {
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure(LexiSnapBridgeError.coreError("收到无效的 HTTP 响应"))
            }
            guard (200...299).contains(http.statusCode) else {
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let err = obj["error"] as? [String: Any],
                   let msg = err["message"] as? String {
                    return .failure(LexiSnapBridgeError.httpError(http.statusCode, msg))
                }
                return .failure(LexiSnapBridgeError.httpError(http.statusCode, "无法获取模型列表"))
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure(LexiSnapBridgeError.coreError("上游返回的模型列表不是有效 JSON"))
            }

            var ids: [String] = []
            if let dataList = json["data"] as? [[String: Any]] {
                for item in dataList {
                    if let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty {
                        ids.append(id)
                    }
                }
            } else if let ollamaList = json["models"] as? [[String: Any]] {
                for item in ollamaList {
                    if let name = (item["name"] as? String) ?? (item["id"] as? String),
                       !name.trimmingCharacters(in: .whitespaces).isEmpty {
                        ids.append(name)
                    }
                }
            }

            // Preserve deduplicated sorted order
            var seen = Set<String>()
            let unique = ids.filter { seen.insert($0).inserted }.sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            if unique.isEmpty {
                return .failure(LexiSnapBridgeError.coreError("上游接口未返回任何可用模型"))
            }
            return .success(unique)
        } catch {
            return .failure(error)
        }
    }
}
