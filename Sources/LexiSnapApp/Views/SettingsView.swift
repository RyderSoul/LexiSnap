import AppKit
import LexiSnapBridge
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

public struct SettingsView: View {
    @ObservedObject var viewModel: LookupViewModel
    @ObservedObject var updateService: UpdateService
    @State private var draft: AppSettings
    @State private var accessibilityOK: Bool = PermissionChecker.isAccessibilityGranted(prompt: false)
    @State private var screenRecordingOK: Bool = PermissionChecker.isScreenRecordingGranted()
    @State private var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled)
    @State private var launchAtLoginError: String?
    @State private var aiSaveFeedback: String?
    @State private var dictSaveFeedback: String?
    @State private var vocabSaveFeedback: String?
    @State private var hotKeyFeedback: String?
    @State private var trackedGatewayOrigin: String = ""
    @State private var originSwitchNotice: String?

    public init(viewModel: LookupViewModel) {
        self.viewModel = viewModel
        self.updateService = viewModel.updateService
        _draft = State(initialValue: viewModel.settings)
        _trackedGatewayOrigin = State(initialValue: Self.extractOrigin(from: viewModel.settings.apiBaseURL))
    }

    public var body: some View {
        TabView(selection: $viewModel.selectedSettingsTab) {
            aiSettingsTab
                .tabItem { Label("AI 网关", systemImage: "sparkles") }
                .tag(0)

            dictionarySettingsTab
                .tabItem { Label("离线词典", systemImage: "book.closed") }
                .tag(1)

            vocabSettingsTab
                .tabItem { Label("个人词库", systemImage: "checklist") }
                .tag(2)

            shortcutsAndPermissionsTab
                .tabItem { Label("快捷键与权限", systemImage: "keyboard") }
                .tag(3)
        }
        .padding(16)
        .frame(width: 580, height: 520)
        .onAppear {
            reloadFromViewModel()
        }
        .onChange(of: viewModel.settingsOpenToken) { _, _ in
            reloadFromViewModel()
        }
    }

    private func reloadFromViewModel() {
        draft = viewModel.settings
        trackedGatewayOrigin = Self.extractOrigin(from: viewModel.settings.apiBaseURL)
        originSwitchNotice = nil
        aiSaveFeedback = nil
        dictSaveFeedback = nil
        vocabSaveFeedback = nil
        hotKeyFeedback = nil
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        launchAtLoginError = nil
        refreshPermissions()
        if !draft.apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            viewModel.fetchUpstreamModels(baseURL: draft.apiBaseURL, apiKey: draft.apiKey, silentOnError: true)
        }
    }

    private static func extractOrigin(from rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: normalized),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return trimmed.lowercased()
        }
        let scheme = (components.scheme ?? "https").lowercased()
        if let port = components.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    private var aiSettingsTab: some View {
        Form {
            Section("OpenAI 兼容网关") {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Base URL", text: $draft.apiBaseURL, prompt: Text("https://api.openai.com/v1"))
                        .onChange(of: draft.apiBaseURL) { _, newValue in
                            viewModel.invalidateConnectionTest()
                            aiSaveFeedback = nil
                            let newOrigin = Self.extractOrigin(from: newValue)
                            if !trackedGatewayOrigin.isEmpty,
                               !newOrigin.isEmpty,
                               newOrigin != trackedGatewayOrigin {
                                viewModel.clearFetchedModels()
                                if !draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    draft.apiKey = ""
                                    originSwitchNotice = "检测到网关域名变化，为防止旧密钥发给新服务已自动清空 API Key，请重新输入。"
                                }
                                trackedGatewayOrigin = newOrigin
                            } else if trackedGatewayOrigin.isEmpty {
                                trackedGatewayOrigin = newOrigin
                            }
                        }
                    Text("填写根域名或带 /v1 路径（如 https://example.com 或 https://example.com/v1），将自动补全接口路径")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                SecureField("API Key", text: $draft.apiKey, prompt: Text("sk-...（本地 Ollama 可留空）"))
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

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("Model", text: $draft.model, prompt: Text("如 gpt-4o-mini / deepseek-chat"))
                            .onChange(of: draft.model) { _, _ in
                                viewModel.invalidateConnectionTest()
                                aiSaveFeedback = nil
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
                                Label("选择 (\(viewModel.availableModels.count))", systemImage: "chevron.up.chevron.down")
                                    .font(.caption)
                            }
                            .menuStyle(.borderedButton)
                            .fixedSize()
                        }

                        Button {
                            viewModel.fetchUpstreamModels(baseURL: draft.apiBaseURL, apiKey: draft.apiKey, silentOnError: false)
                        } label: {
                            if viewModel.isFetchingModels {
                                ProgressView()
                                    .controlSize(.mini)
                                    .frame(width: 14, height: 14)
                            } else {
                                Label("获取模型", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.isFetchingModels)
                        .help("从上游 /v1/models 拉取可用模型列表")
                    }

                    if let fetchErr = viewModel.fetchModelsError {
                        Text("获取模型失败：\(fetchErr)（仍可手动输入模型名）")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    } else if !viewModel.availableModels.isEmpty {
                        Text("已检测到 \(viewModel.availableModels.count) 个上游模型，可下拉点选或手动输入")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("格式示例：gpt-4o-mini、deepseek-chat、claude-sonnet-4；点右侧「获取模型」可自动拉取上游列表")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("单词查词时自动流式补充 AI 词典精解", isOn: $draft.autoStreamAIForWords)
                Toggle("截图 OCR 识别后自动发送给 AI（默认关闭，仅本地识别）", isOn: $draft.autoStreamAIForOCR)
            }

            Section("附加 Prompt（已内置 NextAI 风格词典精解 / 翻译 / 润色 / 总结 / 句法拆解 / 代码报错提示词，通常留空即可）") {
                TextEditor(text: $draft.customPrompt)
                    .font(.system(size: 12.5))
                    .frame(height: 60)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .onChange(of: draft.customPrompt) { _, _ in
                        viewModel.invalidateConnectionTest()
                        aiSaveFeedback = nil
                    }
            }

            HStack(spacing: 10) {
                Button("保存 AI 设置") {
                    viewModel.invalidateConnectionTest()
                    if viewModel.saveAISettings(from: draft) {
                        trackedGatewayOrigin = Self.extractOrigin(from: draft.apiBaseURL)
                        originSwitchNotice = nil
                        aiSaveFeedback = "AI 设置已保存"
                    } else {
                        aiSaveFeedback = "保存失败"
                    }
                }
                .buttonStyle(.borderedProminent)

                Button(viewModel.isTestingConnection ? "测试中..." : "测试连接") {
                    aiSaveFeedback = nil
                    // Test ephemeral draft directly without overwriting saved settings
                    viewModel.testAIConnection(using: draft)
                }
                .disabled(viewModel.isTestingConnection)

                if let msg = viewModel.connectionTestMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(msg.contains("失败") ? .red : .green)
                        .lineLimit(2)
                } else if let feedback = aiSaveFeedback {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(feedback.contains("失败") ? .red : .green)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var dictionarySettingsTab: some View {
        Form {
            Section("当前 ECDICT 离线词典状态") {
                LabeledContent("状态") {
                    if viewModel.dictionaryStatus.available {
                        StatusPill(
                            text: viewModel.dictionaryStatus.isSample ? "精简示例库" : "完整离线词典",
                            color: viewModel.dictionaryStatus.isSample ? .orange : .green
                        )
                    } else {
                        StatusPill(text: "未加载", color: .red)
                    }
                }
                LabeledContent("收录词条数") {
                    Text("\(viewModel.dictionaryStatus.entryCount) 条")
                        .font(.body.monospacedDigit())
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前文件路径")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(viewModel.dictionaryStatus.path.isEmpty ? "—" : viewModel.dictionaryStatus.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                }
            }

            Section("自定义 SQLite 词典路径（留空则自动加载默认完整库或内置示例库）") {
                HStack(spacing: 8) {
                    TextField("stardict.db / ecdict.sqlite 路径", text: $draft.ecdictDBPath)
                        .textFieldStyle(.roundedBorder)
                    Button("选择...") {
                        pickFile(allowedExtensions: ["db", "sqlite", "sqlite3"]) { path in
                            draft.ecdictDBPath = path
                            dictSaveFeedback = viewModel.saveDictionaryPath(path) ? "已切换词典路径" : "保存失败"
                        }
                    }
                }

                HStack {
                    Button("保存词典与发音设置") {
                        dictSaveFeedback = viewModel.saveDictionarySettings(from: draft) ? "已保存" : "保存失败"
                    }
                    .buttonStyle(.borderedProminent)

                    Button("复制完整 ECDICT 下载命令") {
                        let cmd = "python3 scripts/build_ecdict.py --download --output ~/Library/Application\\ Support/LexiSnap/stardict.db"
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(cmd, forType: .string)
                        dictSaveFeedback = "已复制下载命令到剪贴板"
                    }

                    if let feedback = dictSaveFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(feedback.contains("失败") ? .red : .green)
                    }
                }
            }

            Section("原生发音设置") {
                Picker("默认发音口音", selection: $draft.speechVoice) {
                    Text("美式英语 (en-US)").tag("en-US")
                    Text("英式英语 (en-GB)").tag("en-GB")
                }
                Slider(value: $draft.speechRate, in: 0.35...0.60) {
                    Text("语速 (\(String(format: "%.2f", draft.speechRate)))")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var vocabSettingsTab: some View {
        Form {
            Section("VOCAB.md 个人学习闭环") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("VOCAB.md 文件路径")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("~/Documents/english_coach/VOCAB.md", text: $draft.vocabFilePath)
                            .textFieldStyle(.roundedBorder)
                        Button("选择...") {
                            pickFile(allowedExtensions: ["md", "markdown"]) { path in
                                draft.vocabFilePath = path
                                vocabSaveFeedback = viewModel.saveVocabPath(path) ? "已更新词库路径" : "保存失败"
                            }
                        }
                    }
                }
                HStack {
                    Button("保存并重新扫描") {
                        vocabSaveFeedback = viewModel.saveVocabPath(draft.vocabFilePath) ? "已保存并刷新" : "保存失败"
                    }
                    .buttonStyle(.borderedProminent)

                    Button("刷新统计") {
                        viewModel.refreshStatuses()
                        vocabSaveFeedback = "统计已刷新"
                    }

                    if let feedback = vocabSaveFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(feedback.contains("失败") ? .red : .green)
                    }
                }
            }

            Section("实时解析统计（只读，绝不改动其他结构）") {
                let s = viewModel.vocabSummary
                LabeledContent("文件状态") {
                    StatusPill(
                        text: s.available ? "已连接" : "未找到（优雅降级）",
                        color: s.available ? .green : .orange
                    )
                }
                LabeledContent("形近词排雷库") { Text("\(s.confusableCount) 组") }
                LabeledContent("分层追踪词库") {
                    Text("\(s.trackedCount) 词（① \(s.tier1Count) · ② \(s.tier2Count) · ③ \(s.tier3Count) · ④ \(s.tier4Count)）")
                }
                LabeledContent("待消化生词池") { Text("\(s.inboxCount) 条") }
            }
        }
        .formStyle(.grouped)
    }

    private var shortcutsAndPermissionsTab: some View {
        Form {
            Section("软件更新（GitHub Releases）") {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前版本 v\(updateService.currentVersion) (\(updateService.currentBuild))")
                            .fontWeight(.medium)
                        Text("自动校验 SHA-256 并在软件内原地替换重启")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await updateService.checkForUpdates() }
                    } label: {
                        if case .checking = updateService.state {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("检查更新")
                        }
                    }
                    .disabled({
                        switch updateService.state {
                        case .checking, .downloading: return true
                        default: return false
                        }
                    }())
                }

                switch updateService.state {
                case .idle:
                    EmptyView()
                case .checking:
                    Text("正在查询 GitHub 最新版本...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .upToDate(let current):
                    Label("当前 v\(current) 已是最新版本", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                case .updateAvailable(let info):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("发现新版本 v\(info.version)", systemImage: "arrow.down.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Button("查看日志") {
                                NSWorkspace.shared.open(info.htmlURL)
                            }
                            .controlSize(.small)
                            Button("立即下载并更新") {
                                Task { await updateService.downloadAndInstall(info) }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        if !info.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(info.notes)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(4)
                        }
                    }
                case .downloading(let progress):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .readyToRelaunch(let msg):
                    Label(msg, systemImage: "arrow.clockwise.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                case .failed(let msg):
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("通用") {
                Toggle("登录时自动启动 LexiSnap", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                            launchAtLoginError = nil
                        } catch {
                            launchAtLogin = (SMAppService.mainApp.status == .enabled)
                            launchAtLoginError = "切换自启动失败：\(error.localizedDescription)"
                        }
                    }
                if let err = launchAtLoginError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }

            Section("全局快捷键（点击录制，按 Esc 取消）") {
                LabeledContent("划词查词 / 翻译") {
                    ShortcutRecorderButton(value: $draft.hotkeyLookup) {
                        saveHotKeysDraft()
                    }
                }
                LabeledContent("区域截图 OCR（本地识别）") {
                    ShortcutRecorderButton(value: $draft.hotkeyOCR) {
                        saveHotKeysDraft()
                    }
                }
                LabeledContent("唤起浮窗并聚焦输入") {
                    ShortcutRecorderButton(value: $draft.hotkeyQuickInput) {
                        saveHotKeysDraft()
                    }
                }

                HStack {
                    Button("恢复默认快捷键") {
                        draft.hotkeyLookup = "opt+d"
                        draft.hotkeyOCR = "opt+shift+o"
                        draft.hotkeyQuickInput = "opt+shift+l"
                        saveHotKeysDraft()
                    }
                    if let fb = hotKeyFeedback {
                        Text(fb)
                            .font(.caption)
                            .foregroundStyle(fb.contains("失败") ? .red : .green)
                    }
                }
            }

            if !viewModel.hotKeyWarnings.isEmpty {
                Section("快捷键注册提醒") {
                    ForEach(viewModel.hotKeyWarnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section("窗口内快捷键") {
                LabeledContent("关闭当前窗口（浮窗 / 偏好设置）") { KeyCapGroup(["⌘ W", "Esc"]) }
                LabeledContent("聚焦顶部输入框并全选") { KeyCapGroup(["⌘ L", "⌘ F"]) }
                LabeledContent("快速切换 AI 模式（词典精解～代码报错）") { KeyCapGroup(["⌘ 1 ~ 6"]) }
                LabeledContent("重新生成 AI 结果 / 固定置顶") { KeyCapGroup(["⌘ R", "⌘ P"]) }
                LabeledContent("复制选中文字 / 复制整段结果") { KeyCapGroup(["⌘ C", "⇧ ⌘ C"]) }
                LabeledContent("朗读当前词或原文 / 加入生词池") { KeyCapGroup(["⌘ E", "⌘ S"]) }
            }

            Section("macOS 系统权限") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("辅助功能（Accessibility）")
                            .fontWeight(.medium)
                        Text("用于全局划词自动读取选中文字")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(text: accessibilityOK ? "已授权" : "未授权", color: accessibilityOK ? .green : .orange)
                    Button("前往设置") {
                        _ = PermissionChecker.isAccessibilityGranted(prompt: true)
                        PermissionChecker.openAccessibilitySettings()
                    }
                }

                HStack {
                    VStack(alignment: .leading) {
                        Text("屏幕录制（Screen Recording）")
                            .fontWeight(.medium)
                        Text("仅在使用区域截图 OCR 时需要；macOS 15+ 授权后可能需要重启 LexiSnap 生效")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    StatusPill(text: screenRecordingOK ? "已授权" : "未授权", color: screenRecordingOK ? .green : .orange)
                    Button("前往设置") {
                        PermissionChecker.requestScreenRecording()
                        PermissionChecker.openScreenRecordingSettings()
                    }
                }

                HStack(spacing: 10) {
                    Button("重新检测权限状态") {
                        refreshPermissions()
                    }
                    Button("重启 LexiSnap 使权限生效") {
                        viewModel.relaunchApp()
                    }
                }
                Text("提示：使用临时签名版本升级覆盖后，如系统设置显示已开启但仍提示未授权，请在隐私列表选中 LexiSnap 点「-」移除后重新添加，再点击「重启 LexiSnap」。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func saveHotKeysDraft() {
        let ok = viewModel.saveHotKeySettings(
            lookup: draft.hotkeyLookup,
            ocr: draft.hotkeyOCR,
            quickInput: draft.hotkeyQuickInput
        )
        hotKeyFeedback = ok ? "快捷键已保存并生效" : "快捷键保存失败"
    }

    private func refreshPermissions() {
        accessibilityOK = PermissionChecker.isAccessibilityGranted(prompt: false)
        screenRecordingOK = PermissionChecker.isScreenRecordingGranted()
    }

    private func pickFile(allowedExtensions: [String], completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let types = allowedExtensions.compactMap { UTType(filenameExtension: $0) }
        if !types.isEmpty {
            panel.allowedContentTypes = types
        }
        if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
        }
    }
}

private struct ShortcutRecorderButton: View {
    @Binding var value: String
    let onCommitted: () -> Void

    @State private var isRecording = false
    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(isRecording ? "请按下组合键..." : HotKeySpec.displayLabel(for: value, fallback: "未设置"))
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .frame(minWidth: 96)
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? .accentColor : nil)

            if !value.isEmpty && !isRecording {
                Button {
                    value = ""
                    onCommitted()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除快捷键")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            // Ignore bare modifier presses; wait for modifier + key (or F1-F12)
            if let spec = HotKeySpec.from(event: event) {
                value = spec.canonicalString
                stopRecording()
                onCommitted()
                return nil
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        isRecording = false
    }
}

private struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}

private struct KeyCapGroup: View {
    let caps: [String]

    init(_ caps: [String]) {
        self.caps = caps
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(caps, id: \.self) { cap in
                Text(cap)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.75)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .shadow(color: .black.opacity(0.06), radius: 0.5, y: 1)
            }
        }
    }
}
