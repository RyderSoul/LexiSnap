import CLexiSnapCore
import Foundation

public final class LexiSnapEngineClient: @unchecked Sendable {
    private let handle: OpaquePointer
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    public static var defaultDataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("LexiSnap", isDirectory: true)
    }

    public init(dataDir: URL = LexiSnapEngineClient.defaultDataDirectory, bundledSampleDB: URL? = nil) throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let rawHandle = dataDir.path.withCString { dataPtr in
            if let samplePath = bundledSampleDB?.path {
                return samplePath.withCString { samplePtr in
                    lexisnap_engine_new(dataPtr, samplePtr)
                }
            } else {
                return lexisnap_engine_new(dataPtr, nil)
            }
        }
        guard let validHandle = rawHandle else {
            throw LexiSnapBridgeError.engineInitFailed
        }
        self.handle = validHandle
    }

    deinit {
        lexisnap_engine_free(handle)
    }

    private func decodeEnvelope<T: Decodable>(_ rawPtr: UnsafeMutablePointer<CChar>?) throws -> T {
        guard let rawPtr else {
            throw LexiSnapBridgeError.nullResponse
        }
        defer { lexisnap_string_free(rawPtr) }

        let jsonStr = String(cString: rawPtr)
        guard let data = jsonStr.data(using: .utf8) else {
            throw LexiSnapBridgeError.invalidUTF8
        }
        let envelope: FfiEnvelope<T>
        do {
            envelope = try decoder.decode(FfiEnvelope<T>.self, from: data)
        } catch {
            // Never include raw JSON payload in errors so API keys or sensitive settings cannot leak
            throw LexiSnapBridgeError.decodingFailed(error.localizedDescription)
        }

        if envelope.ok, let value = envelope.data {
            return value
        }
        throw LexiSnapBridgeError.coreError(envelope.error ?? "Unknown core error")
    }

    public func lookupLocal(query: String, sourceApp: String? = nil) throws -> LocalLookupResponse {
        let ptr: UnsafeMutablePointer<CChar>? = query.withCString { qPtr in
            if let source = sourceApp {
                return source.withCString { sPtr in
                    lexisnap_lookup_local(handle, qPtr, sPtr)
                }
            } else {
                return lexisnap_lookup_local(handle, qPtr, nil)
            }
        }
        return try decodeEnvelope(ptr)
    }

    public func getSettings() throws -> AppSettings {
        let ptr = lexisnap_get_settings(handle)
        return try decodeEnvelope(ptr)
    }

    public func saveSettings(_ settings: AppSettings) throws {
        let data = try encoder.encode(settings)
        guard let jsonStr = String(data: data, encoding: .utf8) else {
            throw LexiSnapBridgeError.invalidUTF8
        }
        let ptr = jsonStr.withCString { cPtr in
            lexisnap_save_settings(handle, cPtr)
        }
        let _: Bool = try decodeEnvelope(ptr)
    }

    public func dictionaryStatus() throws -> DictionaryStatus {
        let ptr = lexisnap_dictionary_status(handle)
        return try decodeEnvelope(ptr)
    }

    public func vocabSummary() throws -> VocabSummary {
        let ptr = lexisnap_vocab_summary(handle)
        return try decodeEnvelope(ptr)
    }

    public func topHistory(limit: Int = 20) throws -> [LookupHistoryEntry] {
        let ptr = lexisnap_top_history(handle, UInt32(max(1, limit)))
        return try decodeEnvelope(ptr)
    }

    private struct AddInboxRequest: Encodable {
        let date: String?
        let source: String
        let term: String
        let meaning: String
    }

    public func addToVocabInbox(
        date: String? = nil,
        source: String,
        term: String,
        meaning: String
    ) throws -> AddInboxResult {
        let payload = AddInboxRequest(date: date, source: source, term: term, meaning: meaning)
        let data = try encoder.encode(payload)
        guard let jsonStr = String(data: data, encoding: .utf8) else {
            throw LexiSnapBridgeError.invalidUTF8
        }
        let ptr = jsonStr.withCString { cPtr in
            lexisnap_add_to_vocab_inbox(handle, cPtr)
        }
        return try decodeEnvelope(ptr)
    }

    private struct BuildAIRequestPayload: Encodable {
        let query: String
        let mode: AIMode
        let contextHint: String?
        let settingsOverride: AppSettings?

        enum CodingKeys: String, CodingKey {
            case query, mode
            case contextHint = "context_hint"
            case settingsOverride = "settings_override"
        }
    }

    public func buildAIRequest(
        query: String,
        mode: AIMode,
        contextHint: String? = nil,
        settingsOverride: AppSettings? = nil
    ) throws -> AIRequestSpec {
        let payload = BuildAIRequestPayload(
            query: query,
            mode: mode,
            contextHint: contextHint,
            settingsOverride: settingsOverride
        )
        let data = try encoder.encode(payload)
        guard let jsonStr = String(data: data, encoding: .utf8) else {
            throw LexiSnapBridgeError.invalidUTF8
        }
        let ptr = jsonStr.withCString { cPtr in
            lexisnap_build_ai_request(handle, cPtr)
        }
        return try decodeEnvelope(ptr)
    }
}
