import AppKit
import LexiSnapBridge
import SwiftUI

public struct FloatingLookupView: View {
    @ObservedObject var viewModel: LookupViewModel
    let onClose: () -> Void
    let onOpenSettings: () -> Void

    @FocusState private var isInputFocused: Bool

    public var body: some View {
        VStack(spacing: 0) {
            dragHandleBar
            headerBar

            Divider()
                .overlay(Color.primary.opacity(0.07))

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let notice = viewModel.permissionNotice {
                        permissionNoticeBanner(notice)
                    }
                    if let resp = viewModel.localResponse {
                        if let confusable = resp.vocab.confusable {
                            confusableBanner(confusable)
                        }
                        if resp.route.kind == .localThenAi {
                            localDictionarySection(resp)
                        }
                        aiSection(resp)
                    } else {
                        emptyPromptView
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)
            }
            .frame(maxHeight: 560)

            Divider()
                .overlay(Color.primary.opacity(0.07))

            footerBar
        }
        .background(.regularMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.32),
                            Color.primary.opacity(0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.75
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .bottom) {
            if let toast = viewModel.toastMessage {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.toastIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    (viewModel.toastIsError ? Color.red : Color.accentColor)
                        .opacity(0.94)
                )
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .padding(.bottom, 48)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewModel.toastMessage)
        .onChange(of: viewModel.focusInputToken) { _, _ in
            isInputFocused = true
        }
    }

    private var dragHandleBar: some View {
        ZStack {
            WindowDragArea()
            Capsule()
                .fill(Color.primary.opacity(0.16))
                .frame(width: 36, height: 3.5)
                .allowsHitTesting(false)
        }
        .frame(height: 13)
        .frame(maxWidth: .infinity)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            // Refined search input capsule
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(isInputFocused ? Color.accentColor : .secondary)
                    .font(.system(size: 12.5, weight: .semibold))

                TextField("输入英文或中文，回车查词 / 翻译...", text: $viewModel.queryText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, weight: .medium))
                    .focused($isInputFocused)
                    .onSubmit {
                        viewModel.performLookup(text: viewModel.queryText, sourceApp: viewModel.sourceApp)
                    }

                if !viewModel.queryText.isEmpty {
                    Button {
                        viewModel.queryText = ""
                        isInputFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清空输入框")
                }

                if !viewModel.sourceApp.isEmpty && viewModel.sourceApp != "LexiSnap" {
                    Text(viewModel.sourceApp)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isInputFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.09),
                        lineWidth: isInputFocused ? 1.25 : 0.75
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            HStack(spacing: 3) {
                PanelIconButton(
                    systemName: viewModel.isPinned ? "pin.fill" : "pin",
                    isActive: viewModel.isPinned,
                    help: viewModel.isPinned ? "已固定置顶 (⌘P)" : "固定置顶浮窗 (⌘P)"
                ) {
                    viewModel.isPinned.toggle()
                }

                PanelIconButton(
                    systemName: "gearshape",
                    isActive: false,
                    help: "偏好设置 (⌘,)",
                    action: onOpenSettings
                )

                PanelIconButton(
                    systemName: "xmark",
                    isActive: false,
                    help: "关闭 (Esc / ⌘W)",
                    action: onClose
                )
            }
        }
        .padding(.horizontal, 13)
        .padding(.top, 2)
        .padding(.bottom, 10)
        .background(WindowDragArea())
    }

    private func permissionNoticeBanner(_ notice: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 13))
                Text("需要系统权限")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button {
                    viewModel.permissionNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Text(notice)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("前往设置开启权限") {
                onOpenSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.11))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func confusableBanner(_ item: ConfusableEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12.5))
                Text("形近词排雷：易串成 \(cleanMarkdownBold(item.confusedWith))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(item.status)
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(item.status.contains("排雷中") ? Color.red.opacity(0.16) : Color.green.opacity(0.16))
                    .foregroundStyle(item.status.contains("排雷中") ? .red : .green)
                    .clipShape(Capsule())
            }
            Text("真实意思：\(item.realMeaning)")
                .font(.system(size: 12.5, weight: .medium))
            Text(cleanMarkdownBold(item.distinction))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color.orange.opacity(0.13), Color.orange.opacity(0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.38), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func localDictionarySection(_ resp: LocalLookupResponse) -> some View {
        Group {
            if resp.route.isChinese {
                reverseDictionarySection(resp)
            } else {
                englishDictionarySection(resp)
            }
        }
    }

    private func reverseDictionarySection(_ resp: LocalLookupResponse) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rev = resp.reverseDictionary, !rev.entries.isEmpty {
                HStack(alignment: .center, spacing: 8) {
                    Text(rev.query)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .textSelection(.enabled)

                    Text("中 → 英")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12))
                        .clipShape(Capsule())

                    Spacer()

                    let ms = Double(rev.elapsedMicros) / 1000.0
                    Text(String(format: "本地 %.2fms", ms))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rev.entries, id: \.word) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Button {
                                viewModel.performLookup(text: entry.word, sourceApp: viewModel.sourceApp)
                            } label: {
                                Text(entry.word)
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("点击查看 \(entry.word) 完整英汉释义")

                            if !entry.phonetic.isEmpty {
                                Text("/\(entry.phonetic)/")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            if entry.oxford {
                                Text("牛津")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.11))
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }

                            Spacer(minLength: 4)

                            Button {
                                viewModel.speakText(entry.word)
                            } label: {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .padding(4)
                                    .background(Color.primary.opacity(0.055))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("朗读 \(entry.word)")
                        }

                        if let firstLine = entry.conciseTranslation.first, !firstLine.isEmpty {
                            Text(firstLine)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                                .padding(.top, -3)
                        }
                    }
                }
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "character.book.closed")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(resp.dictionaryAvailable ? "本地词典未命中直接对应英文词，已交由 AI 翻译" : "未加载离线词典，可在偏好设置导入 ECDICT")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private func englishDictionarySection(_ resp: LocalLookupResponse) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let dict = resp.dictionary {
                let primary = dict.primaryEntry

                HStack(alignment: .center, spacing: 8) {
                    Text(dict.matchedWord)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .textSelection(.enabled)

                    if let lemma = dict.lemma, !lemma.isEmpty,
                       lemma.lowercased() != dict.matchedWord.lowercased() {
                        Text("→ \(lemma)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }

                    Spacer()

                    if let tracked = resp.vocab.tracked {
                        tierBadge(tracked.tier)
                    }

                    if resp.lookupCount > 0 {
                        Text("×\(resp.lookupCount)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.055))
                            .clipShape(Capsule())
                            .help("累计查词 \(resp.lookupCount) 次")
                    }
                }

                // Phonetic + quick speaker + latency
                HStack(spacing: 8) {
                    let phonetic = !dict.entry.phonetic.isEmpty ? dict.entry.phonetic : primary.phonetic
                    if !phonetic.isEmpty {
                        Text("/\(phonetic)/")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Button {
                        viewModel.speakCurrentWord()
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.11))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("朗读 (⌘E)")

                    Spacer()

                    let ms = Double(dict.elapsedMicros) / 1000.0
                    Text(String(format: "本地 %.2fms", ms))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                // Concise Chinese meanings
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(dict.entry.conciseTranslation, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 13.5))
                            .lineSpacing(2)
                            .textSelection(.enabled)
                    }
                    if let base = dict.baseEntry, base.word.lowercased() != dict.entry.word.lowercased() {
                        Divider().opacity(0.4).padding(.vertical, 3)
                        Text("原形 \(base.word)")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        ForEach(base.conciseTranslation, id: \.self) { line in
                            Text(line)
                                .font(.system(size: 13))
                                .lineSpacing(2)
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(.top, 1)

                // Tags (Oxford 3000, Collins, Exams, Freq)
                let tags = !primary.tags.isEmpty ? primary.tags : dict.entry.tags
                if !tags.isEmpty {
                    FlowTagRow(tags: tags)
                        .padding(.top, 2)
                }

                // Exchange forms
                let exchanges = !primary.exchangeSummary.isEmpty ? primary.exchangeSummary : dict.entry.exchangeSummary
                if !exchanges.isEmpty {
                    Text(exchanges.joined(separator: "  ·  "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                // Personal note from VOCAB.md if tracked
                if let tracked = resp.vocab.tracked, !tracked.note.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.accentColor)
                            .padding(.top, 2)
                        Text(tracked.note)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.07))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "book.closed")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(resp.dictionaryAvailable ? "本地离线词典未收录该词条，已交由 AI 解释" : "未加载离线词典，可在偏好设置导入 ECDICT")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private func aiSection(_ resp: LocalLookupResponse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("AI 解释与翻译")
                    .font(.system(size: 12.5, weight: .semibold))

                if viewModel.isStreamingAI {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.leading, 2)
                }

                Spacer()

                if viewModel.isStreamingAI {
                    Button {
                        viewModel.stopAIStream()
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else {
                    Button {
                        viewModel.triggerAIExplanation()
                    } label: {
                        Label(viewModel.aiText.isEmpty ? "生成" : "重新生成", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("重新生成 (⌘R)")
                }
            }

            // Segmented-style AI Mode Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(AIMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        let selected = viewModel.selectedAIMode == mode
                        Button {
                            viewModel.switchAIMode(mode)
                        } label: {
                            Text(mode.displayName)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(
                                    Group {
                                        if selected {
                                            Capsule()
                                                .fill(Color.accentColor)
                                                .shadow(color: Color.accentColor.opacity(0.28), radius: 3, y: 1)
                                        } else {
                                            Capsule().fill(Color.clear)
                                        }
                                    }
                                )
                                .foregroundStyle(selected ? Color.white : .secondary)
                        }
                        .buttonStyle(.plain)
                        .help("\(mode.displayName) (⌘\(idx + 1))")
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.055))
                .clipShape(Capsule())
            }

            if let error = viewModel.aiError {
                VStack(alignment: .leading, spacing: 7) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                    if error.contains("API Key") {
                        Button("前往配置 AI 网关") {
                            onOpenSettings()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if !viewModel.aiText.isEmpty {
                MarkdownContentView(markdown: viewModel.aiText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 1)
            } else if viewModel.isStreamingAI {
                HStack(spacing: 6) {
                    Text("正在流式生成...")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if resp.route.kind == .localThenAi {
                Text("点击右上角「生成」或按 ⌘R 获取专业词典释义、搭配与双语例句。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Text("已完成本地识别（未自动上传云端），点击「生成」或按 ⌘1~⌘6 切换模式即可联网处理。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
    }

    private var emptyPromptView: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 48, height: 48)
                Image(systemName: "text.magnifyingglass")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            Text("划词秒查离线词典 · 中英双向翻译")
                .font(.system(size: 14, weight: .semibold))
            Text("选中英文或中文短词毫秒出 77 万词库与个人排雷；\n长句、代码与报错直连 AI 流式翻译与分析。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .background(cardSurface)
    }

    private var footerBar: some View {
        HStack(spacing: 7) {
            let trimmedQuery = viewModel.queryText.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasActiveContent = !trimmedQuery.isEmpty || viewModel.localResponse != nil
            let inInbox = (trimmedQuery.isEmpty || viewModel.matchesCurrentLocalQuery(trimmedQuery))
                && (viewModel.localResponse?.vocab.inInbox ?? false)

            // Grouped US / UK pronunciation buttons
            HStack(spacing: 0) {
                Button {
                    viewModel.speakCurrentWord(accent: "en-US")
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 10.5))
                        Text("美")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                }
                .buttonStyle(.plain)
                .disabled(!hasActiveContent)
                .help("美式朗读 (⌘E)")

                Divider()
                    .frame(height: 13)
                    .opacity(0.35)

                Button {
                    viewModel.speakCurrentWord(accent: "en-GB")
                } label: {
                    Text("英")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                }
                .buttonStyle(.plain)
                .disabled(!hasActiveContent)
                .help("英式朗读")
            }
            .foregroundStyle(hasActiveContent ? Color.primary : Color.secondary.opacity(0.45))
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Button {
                viewModel.saveCurrentToVocabInbox()
            } label: {
                let shortcutLabel = viewModel.panelGlobalHotKeysActive ? "⌥S" : "⌘S"
                HStack(spacing: 4) {
                    Image(systemName: inInbox ? "checkmark.circle.fill" : "plus.circle")
                        .font(.system(size: 11))
                    Text(inInbox ? "已在生词池" : "生词池 (\(shortcutLabel))")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .foregroundStyle(inInbox ? Color.green : (hasActiveContent ? Color.primary : Color.secondary.opacity(0.45)))
                .background(
                    inInbox
                        ? Color.green.opacity(0.12)
                        : Color(nsColor: .controlBackgroundColor).opacity(0.65)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            inInbox ? Color.green.opacity(0.35) : Color.primary.opacity(0.09),
                            lineWidth: 0.75
                        )
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!hasActiveContent)

            Button {
                viewModel.copyBestResult()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                    Text("复制")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .foregroundStyle(hasActiveContent ? Color.primary : Color.secondary.opacity(0.45))
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                )
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!hasActiveContent)
            .help("复制完整结果 (⇧⌘C)")

            Spacer(minLength: 4)

            Text(viewModel.panelGlobalHotKeysActive ? "Esc 关闭" : "⌘W 关闭")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8.5)
        .background(Color.primary.opacity(0.025))
        .background(WindowDragArea())
    }

    private var cardSurface: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.58))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }

    private func tierBadge(_ tier: VocabTier) -> some View {
        let color: Color = switch tier {
        case .guessing: .red
        case .recognize: .blue
        case .active: .green
        case .mastered: .purple
        }
        return Text(tier.shortLabel)
            .font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func cleanMarkdownBold(_ raw: String) -> String {
        raw.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }
}

private struct PanelIconButton: View {
    let systemName: String
    let isActive: Bool
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isActive ? Color.accentColor : (isHovering ? .primary : .secondary))
                .frame(width: 26, height: 26)
                .background(
                    Circle()
                        .fill(
                            isActive
                                ? Color.accentColor.opacity(0.14)
                                : (isHovering ? Color.primary.opacity(0.08) : Color.clear)
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

private struct FlowTagRow: View {
    let tags: [String]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(tags, id: \.self) { tag in
                    let isOxford = tag == "牛津3000"
                    let isCollins = tag.hasPrefix("柯林斯")
                    Text(tag)
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2.5)
                        .background(
                            isOxford
                                ? Color.accentColor.opacity(0.14)
                                : (isCollins ? Color.orange.opacity(0.12) : Color.primary.opacity(0.055))
                        )
                        .foregroundStyle(
                            isOxford
                                ? Color.accentColor
                                : (isCollins ? Color.orange : .secondary)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
        }
    }
}

/// Native AppKit drag region calling `window.performDrag(with:)` directly so the floating NSPanel
/// drags smoothly even over SwiftUI NSHostingView material backgrounds.
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}

    final class DragHandleNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// Native AppKit NSTextView-backed Markdown renderer:
/// supports smooth cross-line mouse drag selection, double-click word selection,
/// right-click Copy context menu, and Cmd+C even inside a non-activating floating NSPanel.
private struct MarkdownContentView: NSViewRepresentable {
    let markdown: String

    func makeNSView(context: Context) -> AutoSizingSelectableTextView {
        let textView = AutoSizingSelectableTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.importsGraphics = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        return textView
    }

    func updateNSView(_ textView: AutoSizingSelectableTextView, context: Context) {
        if textView.lastRenderedMarkdown == markdown {
            return
        }
        textView.lastRenderedMarkdown = markdown
        let selectedRange = textView.selectedRange()
        let attributed = Self.buildAttributedString(from: markdown)
        textView.textStorage?.setAttributedString(attributed)
        let newLen = attributed.length
        if selectedRange.location + selectedRange.length <= newLen, selectedRange.length > 0 {
            textView.setSelectedRange(selectedRange)
        }
        textView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AutoSizingSelectableTextView, context: Context) -> CGSize? {
        let width = max(proposal.width ?? 380, 120)
        return nsView.measureHeight(forWidth: width)
    }

    final class AutoSizingSelectableTextView: NSTextView {
        var lastRenderedMarkdown: String = ""

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if let win = window, !win.isKeyWindow {
                win.makeKey()
            }
            super.mouseDown(with: event)
        }

        func measureHeight(forWidth width: CGFloat) -> CGSize {
            guard let tc = textContainer, let lm = layoutManager else {
                return CGSize(width: width, height: 24)
            }
            if abs(tc.containerSize.width - width) > 0.5 {
                tc.containerSize = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            return CGSize(width: width, height: max(ceil(used.height) + 4, 20))
        }
    }

    private static func buildAttributedString(from markdown: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        let baseFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 12.2, weight: .medium)

        for (idx, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if idx > 0 {
                result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
            }
            if trimmed.isEmpty {
                continue
            }

            let paragraphStyle = NSMutableParagraphStyle()
            paragraphStyle.lineSpacing = 4
            paragraphStyle.paragraphSpacing = 3.5

            let displayLine: String
            let isHeading: Bool
            if let stripped = stripHeadingPrefix(trimmed) {
                displayLine = stripped
                isHeading = true
                paragraphStyle.paragraphSpacingBefore = idx == 0 ? 0 : 6
            } else if trimmed.hasPrefix("**") && (trimmed.hasSuffix("：**") || trimmed.hasSuffix(":**")) {
                displayLine = trimmed
                isHeading = true
                paragraphStyle.paragraphSpacingBefore = idx == 0 ? 0 : 6
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                displayLine = "•  " + String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                isHeading = false
                paragraphStyle.firstLineHeadIndent = 3
                paragraphStyle.headIndent = 15
            } else {
                displayLine = trimmed
                isHeading = false
            }

            let lineAttr = renderInlineMarkdown(
                displayLine,
                baseFont: isHeading ? boldFont : baseFont,
                boldFont: boldFont,
                codeFont: codeFont,
                paragraphStyle: paragraphStyle
            )
            result.append(lineAttr)
        }
        return result
    }

    private static func stripHeadingPrefix(_ s: String) -> String? {
        for prefix in ["### ", "## ", "# "] {
            if s.hasPrefix(prefix) {
                return String(s.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func renderInlineMarkdown(
        _ raw: String,
        baseFont: NSFont,
        boldFont: NSFont,
        codeFont: NSFont,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]

        guard let parsed = try? AttributedString(markdown: raw, options: options) else {
            return NSAttributedString(string: raw, attributes: baseAttrs)
        }

        let mutable = NSMutableAttributedString()
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            var attrs = baseAttrs
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    attrs[.font] = codeFont
                    attrs[.foregroundColor] = NSColor.controlAccentColor
                    attrs[.backgroundColor] = NSColor.controlAccentColor.withAlphaComponent(0.09)
                } else if intent.contains(.stronglyEmphasized) {
                    attrs[.font] = boldFont
                } else if intent.contains(.emphasized) {
                    attrs[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                }
            }
            mutable.append(NSAttributedString(string: text, attributes: attrs))
        }
        return mutable
    }
}
