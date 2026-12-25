import SwiftUI

struct LookupTabView: View {
    @ObservedObject var viewModel: IOSLookupViewModel
    @FocusState private var isSearchFocused: Bool
    @State private var showReasoning = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    searchBar

                    if viewModel.hasClipboardPrompt {
                        clipboardPromptBanner
                    }

                    if let initError = viewModel.engineInitError {
                        errorCard("引擎初始化异常：\(initError)")
                    }

                    if let resp = viewModel.localResponse {
                        if let confusable = resp.vocab.confusable {
                            confusableBanner(confusable)
                        }
                        if resp.route.kind == .localThenAi {
                            localDictionarySection(resp)
                        }
                        aiSection(resp)
                        actionFooterBar
                    } else {
                        emptyPromptSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("LexiSnap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PasteButton(payloadType: String.self) { strings in
                        isSearchFocused = false
                        viewModel.handlePastedStrings(strings)
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
            }
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(isSearchFocused ? Color.accentColor : .secondary)
                .font(.system(size: 16, weight: .semibold))

            TextField("输入英文或中文，回车查词 / 翻译", text: $viewModel.queryText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(false)
                .submitLabel(.search)
                .focused($isSearchFocused)
                .onSubmit {
                    isSearchFocused = false
                    viewModel.performLookup(text: viewModel.queryText, sourceApp: "手动输入")
                }

            if !viewModel.queryText.isEmpty {
                Button {
                    viewModel.queryText = ""
                    viewModel.localResponse = nil
                    viewModel.stopAIStream()
                    viewModel.aiText = ""
                    viewModel.aiReasoning = ""
                    viewModel.aiError = nil
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                        .font(.system(size: 16))
                }
                .buttonStyle(.plain)
            }

            Button {
                isSearchFocused = false
                viewModel.performLookup(text: viewModel.queryText, sourceApp: "手动输入")
            } label: {
                Text("查询")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.accentColor)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSearchFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08),
                    lineWidth: isSearchFocused ? 1.4 : 0.75
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Clipboard Banner (System PasteButton, Zero Passive Read)

    private var clipboardPromptBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard.fill")
                .foregroundStyle(Color.accentColor)
                .font(.system(size: 18))

            VStack(alignment: .leading, spacing: 2) {
                Text("剪贴板有新文本")
                    .font(.subheadline.weight(.semibold))
                Text("点击右侧按钮主动粘贴查词")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            PasteButton(payloadType: String.self) { strings in
                isSearchFocused = false
                viewModel.handlePastedStrings(strings)
            }
            .buttonBorderShape(.capsule)

            Button {
                viewModel.dismissClipboardPrompt()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.accentColor.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Confusable Warning

    private func confusableBanner(_ item: ConfusableEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("形近词排雷：易串成 \(cleanMarkdownBold(item.confusedWith))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(item.status)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(item.status.contains("排雷中") ? Color.red.opacity(0.16) : Color.green.opacity(0.16))
                    .foregroundStyle(item.status.contains("排雷中") ? .red : .green)
                    .clipShape(Capsule())
            }
            Text("真实意思：\(item.realMeaning)")
                .font(.subheadline.weight(.medium))
            Text(cleanMarkdownBold(item.distinction))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.11))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Local Dictionary Cards

    @ViewBuilder
    private func localDictionarySection(_ resp: LocalLookupResponse) -> some View {
        if resp.route.isChinese {
            reverseDictionaryCard(resp)
        } else {
            englishDictionaryCard(resp)
        }
    }

    private func reverseDictionaryCard(_ resp: LocalLookupResponse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let rev = resp.reverseDictionary, !rev.entries.isEmpty {
                HStack(alignment: .center, spacing: 8) {
                    Text(rev.query)
                        .font(.title3.weight(.bold))
                        .textSelection(.enabled)

                    Text("中 → 英")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12))
                        .clipShape(Capsule())

                    Spacer()

                    let ms = Double(rev.elapsedMicros) / 1000.0
                    Text(String(format: "本地 %.2fms", ms))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(rev.entries, id: \.word) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Button {
                                    viewModel.performLookup(text: entry.word, sourceApp: "汉英反查")
                                } label: {
                                    Text(entry.word)
                                        .font(.headline)
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)

                                if !entry.phonetic.isEmpty {
                                    Text("/\(entry.phonetic)/")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                if entry.oxford {
                                    Text("牛津")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.12))
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }

                                Spacer()

                                Button {
                                    viewModel.speakText(entry.word)
                                } label: {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                        .padding(7)
                                        .background(Color.accentColor.opacity(0.11))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }

                            if let firstLine = entry.conciseTranslation.first, !firstLine.isEmpty {
                                Text(firstLine)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "character.book.closed")
                        .foregroundStyle(.secondary)
                    Text(resp.dictionaryAvailable ? "本地词典未命中直接对应英文词，可点击下方 AI 翻译" : "未加载离线词典，可在「设置」导入 ECDICT")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func englishDictionaryCard(_ resp: LocalLookupResponse) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let dict = resp.dictionary {
                let primary = dict.primaryEntry

                HStack(alignment: .center, spacing: 8) {
                    Text(dict.matchedWord)
                        .font(.title2.weight(.bold))
                        .textSelection(.enabled)

                    if let lemma = dict.lemma, !lemma.isEmpty,
                       lemma.lowercased() != dict.matchedWord.lowercased() {
                        Text("→ \(lemma)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }

                    Spacer()

                    if let tracked = resp.vocab.tracked {
                        tierBadge(tracked.tier)
                    }

                    if resp.lookupCount > 0 {
                        Text("×\(resp.lookupCount)")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.06))
                            .clipShape(Capsule())
                    }
                }

                HStack(spacing: 8) {
                    let phonetic = !dict.entry.phonetic.isEmpty ? dict.entry.phonetic : primary.phonetic
                    if !phonetic.isEmpty {
                        Text("/\(phonetic)/")
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Button {
                        viewModel.speakCurrentWord()
                    } label: {
                        Label("发音", systemImage: "speaker.wave.2.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    let ms = Double(dict.elapsedMicros) / 1000.0
                    Text(String(format: "本地 %.2fms", ms))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(dict.entry.conciseTranslation, id: \.self) { line in
                        Text(line)
                            .font(.body)
                            .textSelection(.enabled)
                    }

                    if let base = dict.baseEntry, base.word.lowercased() != dict.entry.word.lowercased() {
                        Divider().padding(.vertical, 4)
                        Text("原形 \(base.word)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(base.conciseTranslation, id: \.self) { line in
                            Text(line)
                                .font(.subheadline)
                                .textSelection(.enabled)
                        }
                    }
                }

                let tags = !primary.tags.isEmpty ? primary.tags : dict.entry.tags
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tags, id: \.self) { tag in
                                let isOxford = tag == "牛津3000"
                                let isCollins = tag.hasPrefix("柯林斯")
                                Text(tag)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        isOxford
                                            ? Color.accentColor.opacity(0.14)
                                            : (isCollins ? Color.orange.opacity(0.12) : Color.primary.opacity(0.06))
                                    )
                                    .foregroundStyle(
                                        isOxford ? Color.accentColor : (isCollins ? Color.orange : .secondary)
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                }

                let exchanges = !primary.exchangeSummary.isEmpty ? primary.exchangeSummary : dict.entry.exchangeSummary
                if !exchanges.isEmpty {
                    Text(exchanges.joined(separator: "  ·  "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let tracked = resp.vocab.tracked, !tracked.note.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .padding(.top, 2)
                        Text(tracked.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "book.closed")
                        .foregroundStyle(.secondary)
                    Text(resp.dictionaryAvailable ? "本地离线词典未收录该词条，可交由 AI 解释" : "未加载离线词典，可在「设置」导入 ECDICT")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    // MARK: - AI Section

    private func aiSection(_ resp: LocalLookupResponse) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.accentColor)
                Text("AI 解释与翻译")
                    .font(.subheadline.weight(.semibold))

                if viewModel.isStreamingAI {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.leading, 2)
                }

                Spacer()

                if viewModel.isStreamingAI {
                    Button {
                        viewModel.stopAIStream()
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button {
                        viewModel.triggerAIExplanation()
                    } label: {
                        Label(viewModel.aiText.isEmpty ? "生成" : "重新生成", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // 6 AI Mode Pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(AIMode.allCases) { mode in
                        let selected = viewModel.selectedAIMode == mode
                        Button {
                            viewModel.switchAIMode(mode)
                        } label: {
                            Text(mode.displayName)
                                .font(.caption.weight(selected ? .semibold : .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(selected ? Color.accentColor : Color.primary.opacity(0.06))
                                .foregroundStyle(selected ? .white : .secondary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !viewModel.aiReasoning.isEmpty {
                DisclosureGroup("思考过程", isExpanded: $showReasoning) {
                    Text(viewModel.aiReasoning)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }

            if let error = viewModel.aiError {
                VStack(alignment: .leading, spacing: 8) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    if error.contains("API Key") || error.contains("网关") {
                        Button("前往配置 AI 网关") {
                            viewModel.selectedTab = .settings
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if !viewModel.aiText.isEmpty {
                IOSMarkdownTextView(markdown: viewModel.aiText, isStreaming: viewModel.isStreamingAI)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if viewModel.isStreamingAI {
                Text("正在流式生成...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else if resp.route.kind == .localThenAi {
                Text("点击右上角「生成」或切换模式，获取词典精解、例句与语境分析。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("已完成本地识别（未自动上传云端），点击「生成」或任一模式即可联网分析。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    // MARK: - Action Footer Bar

    private var actionFooterBar: some View {
        let trimmedQuery = viewModel.queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let inInbox = (trimmedQuery.isEmpty || viewModel.matchesCurrentLocalQuery(trimmedQuery))
            && (viewModel.localResponse?.vocab.inInbox ?? false)
        let copyText = viewModel.bestCopyableResult()

        return HStack(spacing: 8) {
            HStack(spacing: 0) {
                Button {
                    viewModel.speakCurrentWord(accent: "en-US")
                } label: {
                    Label("美", systemImage: "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)

                Divider().frame(height: 16)

                Button {
                    viewModel.speakCurrentWord(accent: "en-GB")
                } label: {
                    Text("英")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                viewModel.saveCurrentToVocabInbox()
            } label: {
                Label(inInbox ? "已在生词池" : "入生词池", systemImage: inInbox ? "checkmark.circle.fill" : "plus.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(inInbox ? .green : .primary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(inInbox ? Color.green.opacity(0.13) : Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                viewModel.copyBestResult()
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            if !copyText.isEmpty {
                ShareLink(item: copyText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Empty State

    private var emptyPromptSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 56, height: 56)
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text("毫秒级离线词典 · 中英双向翻译")
                    .font(.headline)
                Text("内置 Rust 核心引擎，支持英文词形还原、汉英反查、个人 VOCAB.md 排雷与 OpenAI 兼容流式精解。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    ForEach(["adopted", "affect", "采纳", "orchestrate"], id: \.self) { sample in
                        Button(sample) {
                            viewModel.performLookup(text: sample, sourceApp: "快速示例")
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.10))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))

            if !viewModel.recentHistory.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("最近查询")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                        ForEach(viewModel.recentHistory) { item in
                            Button {
                                viewModel.performLookup(text: item.term, sourceApp: "历史记录")
                            } label: {
                                HStack(spacing: 4) {
                                    Text(item.term)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text("×\(item.count)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color(uiColor: .secondarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.red)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func tierBadge(_ tier: VocabTier) -> some View {
        let color: Color = switch tier {
        case .guessing: .red
        case .recognize: .blue
        case .active: .green
        case .mastered: .purple
        }
        return Text(tier.shortLabel)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func cleanMarkdownBold(_ raw: String) -> String {
        raw.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }
}
