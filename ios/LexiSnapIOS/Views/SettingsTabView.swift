import SwiftUI
import UniformTypeIdentifiers

struct SettingsTabView: View {
    @ObservedObject var viewModel: IOSLookupViewModel

    @State private var draft: AppSettings
    @State private var trackedGatewayOrigin: String
    @State private var hasLoadedInitialDraft = false
    @State private var originSwitchNotice: String?
    @State private var aiSaveFeedback: String?
    @State private var dictFeedback: String?
    @State private var vocabFeedback: String?
    @State private var showAPIKey = false

    @State private var showDictionaryImporter = false
    @State private var showVocabImporter = false

    init(viewModel: IOSLookupViewModel) {
        self.viewModel = viewModel
        _draft = State(initialValue: viewModel.settings)
        _trackedGatewayOrigin = State(initialValue: Self.extractOrigin(from: viewModel.settings.apiBaseURL) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                aiGatewaySection
                dictionarySection
                vocabSection
                speechAndInteractionSection
                aboutSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if !hasLoadedInitialDraft {
                    draft = viewModel.settings
                    trackedGatewayOrigin = Self.extractOrigin(from: viewModel.settings.apiBaseURL) ?? ""
                    hasLoadedInitialDraft = true
                }
                viewModel.refreshStatuses()
            }
            .fileImporter(
                isPresented: $showDictionaryImporter,
                allowedContentTypes: Self.dictionaryContentTypes,
                allowsMultipleSelection: false
            ) { result in
                handleDictionaryImport(result)
            }
            .fileImporter(
                isPresented: $showVocabImporter,
                allowedContentTypes: Self.vocabContentTypes,
                allowsMultipleSelection: false
            ) { result in
                handleVocabImport(result)
            }
        }
    }

    // MARK: - AI Gateway Section

    private var aiGatewaySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Base URL")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("https://api.openai.com/v1", text: $draft.apiBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .onChange(of: draft.apiBaseURL) { _, newValue in
                        viewModel.invalidateConnectionTest()
                        aiSaveFeedback = nil
                        let parsedOrigin = Self.extractOrigin(from: newValue)
                        let originChangedOrInvalid: Bool
                        if let parsedOrigin {
                            originChangedOrInvalid = !trackedGatewayOrigin.isEmpty && parsedOrigin != trackedGatewayOrigin
                        } else {
                            // Emptied or malformed URL: treat as changed so stale Key is never reused
                            originChangedOrInvalid = !trackedGatewayOrigin.isEmpty
                        }

                        if originChangedOrInvalid {
                            viewModel.clearFetchedModels()
                            if !draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                draft.apiKey = ""
                                originSwitchNotice = "检测到网关地址变更或清空，为防止旧密钥发往新服务已自动清空 API Key，请重新输入。"
                            }
                            trackedGatewayOrigin = parsedOrigin ?? ""
                        } else if trackedGatewayOrigin.isEmpty, let parsedOrigin {
                            trackedGatewayOrigin = parsedOrigin
                        }
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("API Key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(showAPIKey ? "隐藏" : "显示") {
                        showAPIKey.toggle()
                    }
                    .font(.caption)
                }
                if showAPIKey {
                    TextField("sk-...（自托管/局域网可留空）", text: $draft.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    SecureField("sk-...（自托管/局域网可留空）", text: $draft.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .onChange(of: draft.apiKey) { _, _ in
                viewModel.invalidateConnectionTest()
                aiSaveFeedback = nil
                if !draft.apiKey.isEmpty {
                    originSwitchNotice = nil
                }
            }

            if let notice = originSwitchNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Model")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("gpt-4o-mini / deepseek-chat", text: $draft.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: draft.model) { _, _ in
                            viewModel.invalidateConnectionTest()
                            aiSaveFeedback = nil
                        }

                    Button {
                        viewModel.fetchUpstreamModels(baseURL: draft.apiBaseURL, apiKey: draft.apiKey, silentOnError: false)
                    } label: {
                        if viewModel.isFetchingModels {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("获取模型", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isFetchingModels)
                }

                if !viewModel.availableModels.isEmpty {
                    Menu {
                        ForEach(viewModel.availableModels, id: \.self) { modelID in
                            Button {
                                draft.model = modelID
                            } label: {
                                if modelID == draft.model {
                                    Label(modelID, systemImage: "checkmark")
                                } else {
                                    Text(modelID)
                                }
                            }
                        }
                    } label: {
                        HStack {
                            Text("从上游列表选择模型（共 \(viewModel.availableModels.count) 个）")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                } else if let fetchErr = viewModel.fetchModelsError {
                    Text("拉取模型失败：\(fetchErr)（仍可手动输入模型名）")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Toggle("单词查词时自动流式补充 AI 精解", isOn: $draft.autoStreamAIForWords)
            Toggle("OCR 识别后自动发送给 AI（默认关闭）", isOn: $draft.autoStreamAIForOCR)

            VStack(alignment: .leading, spacing: 4) {
                Text("附加 Prompt（可选，已内置 6 模式专业提示词）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextEditor(text: $draft.customPrompt)
                    .font(.footnote)
                    .frame(minHeight: 54, maxHeight: 110)
                    .onChange(of: draft.customPrompt) { _, _ in
                        viewModel.invalidateConnectionTest()
                        aiSaveFeedback = nil
                    }
            }

            HStack(spacing: 12) {
                Button("保存 AI 设置") {
                    viewModel.invalidateConnectionTest()
                    if viewModel.saveAISettings(from: draft) {
                        trackedGatewayOrigin = Self.extractOrigin(from: draft.apiBaseURL) ?? ""
                        originSwitchNotice = nil
                        aiSaveFeedback = "AI 设置已保存"
                    } else {
                        aiSaveFeedback = "保存失败"
                    }
                }
                .buttonStyle(.borderedProminent)

                Button(viewModel.isTestingConnection ? "测试中..." : "测试连接") {
                    aiSaveFeedback = nil
                    viewModel.testAIConnection(using: draft)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.isTestingConnection)
            }

            if let msg = viewModel.connectionTestMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(msg.contains("失败") ? .red : .green)
            } else if let fb = aiSaveFeedback {
                Text(fb)
                    .font(.caption)
                    .foregroundStyle(fb.contains("失败") ? .red : .green)
            }
        } header: {
            Text("AI 网关（OpenAI 兼容）")
        } footer: {
            Text("「测试连接」使用当前页面草稿直测，不会覆盖已保存设置；更改或清空网关地址时会自动清空旧 Key。")
        }
    }

    // MARK: - Dictionary Section

    private var dictionarySection: some View {
        Section {
            LabeledContent("词典状态") {
                if viewModel.dictionaryStatus.available {
                    StatusBadge(
                        text: viewModel.dictionaryStatus.isSample ? "内置精简示例库" : "完整离线词典",
                        color: viewModel.dictionaryStatus.isSample ? .orange : .green
                    )
                } else {
                    StatusBadge(text: "未加载", color: .red)
                }
            }

            LabeledContent("收录词条数") {
                Text("\(viewModel.dictionaryStatus.entryCount) 条")
                    .monospacedDigit()
            }

            Button {
                showDictionaryImporter = true
            } label: {
                HStack {
                    Label("导入本地 ECDICT 词典 (.db / .sqlite)", systemImage: "square.and.arrow.down")
                    Spacer()
                    if viewModel.isImportingDictionary {
                        ProgressView()
                    }
                }
            }
            .disabled(viewModel.isImportingDictionary)

            if !viewModel.dictionaryStatus.isSample || !viewModel.settings.ecdictDBPath.isEmpty {
                Button("恢复使用内置示例词典", role: .destructive) {
                    switch viewModel.resetToBundledDictionary() {
                    case .success(let msg):
                        draft.ecdictDBPath = ""
                        dictFeedback = msg
                    case .failure(let err):
                        dictFeedback = "恢复失败：\(err.localizedDescription)"
                    }
                }
            }

            if let dictFeedback {
                Text(dictFeedback)
                    .font(.caption)
                    .foregroundStyle(dictFeedback.contains("失败") ? .red : .green)
            }
        } header: {
            Text("离线词典（ECDICT SQLite）")
        } footer: {
            Text("支持从「文件」App 导入完整 77 万词 stardict.db，导入后会自动校验并复制到沙盒（不占用 iCloud 备份）。")
        }
    }

    // MARK: - VOCAB.md Section

    private var vocabSection: some View {
        let s = viewModel.vocabSummary
        return Section {
            LabeledContent("词库状态") {
                StatusBadge(
                    text: s.available ? "已连接" : "未关联（可导入或新建）",
                    color: s.available ? .green : .orange
                )
            }
            LabeledContent("形近词排雷库") { Text("\(s.confusableCount) 组").monospacedDigit() }
            LabeledContent("分层追踪词库") {
                Text("\(s.trackedCount) 词（①\(s.tier1Count) ②\(s.tier2Count) ③\(s.tier3Count) ④\(s.tier4Count)）")
                    .font(.footnote.monospacedDigit())
            }
            LabeledContent("待消化生词池") { Text("\(s.inboxCount) 条").monospacedDigit() }

            Button {
                showVocabImporter = true
            } label: {
                Label("导入个人 VOCAB.md", systemImage: "doc.badge.plus")
            }

            if !s.available {
                Button {
                    switch viewModel.createStarterVocabFile() {
                    case .success(let msg):
                        draft.vocabFilePath = viewModel.settings.vocabFilePath
                        vocabFeedback = msg
                    case .failure(let err):
                        vocabFeedback = "创建失败：\(err.localizedDescription)"
                    }
                } label: {
                    Label("新建标准 VOCAB.md 模板", systemImage: "doc.plaintext")
                }
            }

            Button {
                viewModel.refreshStatuses()
                vocabFeedback = "已刷新词库统计"
            } label: {
                Label("刷新词库统计", systemImage: "arrow.clockwise")
            }

            if let vocabFeedback {
                Text(vocabFeedback)
                    .font(.caption)
                    .foregroundStyle(vocabFeedback.contains("失败") ? .red : .green)
            }
        } header: {
            Text("个人词库（VOCAB.md 闭环）")
        } footer: {
            Text("导入前会自动备份原有 VOCAB.md；文件保存在「文件 → 我的 iPhone → LexiSnap」，支持直接导出与双向同步。")
        }
    }

    // MARK: - Speech & Interaction Section

    private var speechAndInteractionSection: some View {
        Section {
            Picker("默认英语口音", selection: $draft.speechVoice) {
                Text("美式英语 (en-US)").tag("en-US")
                Text("英式英语 (en-GB)").tag("en-GB")
            }
            .onChange(of: draft.speechVoice) { _, newVoice in
                _ = viewModel.saveSpeechSettings(voice: newVoice, rate: draft.speechRate)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("朗读语速")
                    Spacer()
                    Text(String(format: "%.2f", draft.speechRate))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: $draft.speechRate, in: 0.35...0.60, step: 0.01) {
                    Text("语速")
                } onEditingChanged: { editing in
                    if !editing {
                        _ = viewModel.saveSpeechSettings(voice: draft.speechVoice, rate: draft.speechRate)
                    }
                }
            }

            Button {
                _ = viewModel.saveSpeechSettings(voice: draft.speechVoice, rate: draft.speechRate)
                viewModel.speakText("LexiSnap helps you learn English effortlessly.", accent: draft.speechVoice)
            } label: {
                Label("试听当前发音", systemImage: "speaker.wave.2.fill")
            }

            Toggle("回前台提示剪贴板新内容", isOn: $viewModel.promptClipboardOnForeground)
        } header: {
            Text("发音与隐私交互")
        } footer: {
            Text("「回前台提示剪贴板」默认关闭；开启后也仅检测剪贴板变更状态，绝不静默读取文本，需点击系统粘贴按钮才会查词。")
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "2"

        return Section("关于 LexiSnap iOS") {
            LabeledContent("版本号") {
                Text("v\(version) (\(build))")
                    .monospacedDigit()
            }
            LabeledContent("架构") {
                Text("Rust Core + 原生 SwiftUI")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("侧载友好") {
                Text("单 Target · 零 Extension")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let repoURL = URL(string: "https://github.com/RyderSoul/LexiSnap") {
                Link(destination: repoURL) {
                    Label("GitHub 开源仓库", systemImage: "link")
                }
            }
        }
    }

    // MARK: - Helpers

    private func handleDictionaryImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            dictFeedback = "正在校验并复制离线词典到沙盒..."
            Task {
                let res = await viewModel.importDictionaryFile(from: url)
                switch res {
                case .success(let msg):
                    draft.ecdictDBPath = viewModel.settings.ecdictDBPath
                    dictFeedback = msg
                case .failure(let err):
                    dictFeedback = "导入失败：\(err.localizedDescription)"
                }
            }
        case .failure(let err):
            dictFeedback = "选择文件失败：\(err.localizedDescription)"
        }
    }

    private func handleVocabImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            switch viewModel.importVocabFile(from: url) {
            case .success(let msg):
                draft.vocabFilePath = viewModel.settings.vocabFilePath
                vocabFeedback = msg
            case .failure(let err):
                vocabFeedback = "导入失败：\(err.localizedDescription)"
            }
        case .failure(let err):
            vocabFeedback = "选择文件失败：\(err.localizedDescription)"
        }
    }

    private static var dictionaryContentTypes: [UTType] {
        var types: [UTType] = [.data, .database, .item]
        for ext in ["db", "sqlite", "sqlite3"] {
            if let t = UTType(filenameExtension: ext) {
                types.insert(t, at: 0)
            }
        }
        return types
    }

    private static var vocabContentTypes: [UTType] {
        var types: [UTType] = [.plainText, .text]
        for ext in ["md", "markdown"] {
            if let t = UTType(filenameExtension: ext) {
                types.insert(t, at: 0)
            }
        }
        return types
    }

    /// Returns normalized `scheme://host[:port]`, or `nil` when input is empty or not a valid URL with host.
    private static func extractOrigin(from rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        if let port = components.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}

private struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}
