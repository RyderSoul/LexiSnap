import AppIntents
import Foundation
import UniformTypeIdentifiers

/// Main-target native App Intent (zero Extension, single-certificate sideload friendly):
/// Look up any English or Chinese word/phrase directly in LexiSnap.
struct LookupWordIntent: AppIntent {
    static let title: LocalizedStringResource = "用 LexiSnap 查词"
    static let description = IntentDescription("使用 LexiSnap 本地离线词典与 AI 引擎快速查词或翻译。")
    static let openAppWhenRun: Bool = true

    @Parameter(title: "查询内容")
    var query: String

    static var parameterSummary: some ParameterSummary {
        Summary("用 LexiSnap 查询 \(\.$query)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(value: "", dialog: "请输入要查询的单词或句子。")
        }

        let summary: String = await MainActor.run {
            let vm = IOSLookupViewModel.shared
            vm.selectedTab = .lookup
            vm.performLookup(text: trimmed, sourceApp: "快捷指令")

            if let dict = vm.localResponse?.dictionary {
                let meanings = dict.primaryEntry.conciseTranslation.prefix(2).joined(separator: "；")
                return "\(dict.primaryEntry.word)：\(meanings)"
            }
            if let rev = vm.localResponse?.reverseDictionary, !rev.entries.isEmpty {
                let words = rev.entries.prefix(3).map(\.word).joined(separator: ", ")
                return "\(trimmed) → \(words)"
            }
            return "已在 LexiSnap 中打开查询：\(trimmed)"
        }

        return .result(value: summary, dialog: IntentDialog(stringLiteral: summary))
    }
}

/// Main-target native App Intent (zero Extension):
/// Offline Apple Vision OCR on any screenshot/image, ideal for Action Button / Back Tap workflows.
struct OCRImageIntent: AppIntent {
    static let title: LocalizedStringResource = "用 LexiSnap 离线 OCR 识别图片"
    static let description = IntentDescription("使用 Apple Vision 本机离线识别图片中的中英文文字，并送入 LexiSnap 查词页。")
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "图片",
        supportedTypeIdentifiers: ["public.image"]
    )
    var image: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("用 LexiSnap 离线识别 \(\.$image)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let data = image.data
        let ocrService = IOSOCRService()
        let text = try await ocrService.recognizeText(from: data)

        await MainActor.run {
            IOSLookupViewModel.shared.receiveOCRText(text, forceAI: false)
        }

        let preview = text.count > 120 ? String(text.prefix(120)) + "…" : text
        return .result(
            value: text,
            dialog: IntentDialog(stringLiteral: "已离线识别：\(preview)")
        )
    }
}

struct LexiSnapShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: LookupWordIntent(),
            phrases: [
                "用 \(.applicationName) 查词",
                "使用 \(.applicationName) 翻译",
                "Lookup with \(.applicationName)"
            ],
            shortTitle: "查词",
            systemImageName: "text.magnifyingglass"
        )
        AppShortcut(
            intent: OCRImageIntent(),
            phrases: [
                "用 \(.applicationName) 离线 OCR 识别图片",
                "用 \(.applicationName) 识图翻译",
                "OCR image with \(.applicationName)"
            ],
            shortTitle: "离线 OCR 识图",
            systemImageName: "doc.viewfinder"
        )
    }
}
