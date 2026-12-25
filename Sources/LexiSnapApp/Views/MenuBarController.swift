import AppKit

@MainActor
public final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let onQuickLookup: @MainActor () -> Void
    private let onSelectionLookup: @MainActor () -> Void
    private let onOCRLookup: @MainActor () -> Void
    private let onOpenSettings: @MainActor () -> Void
    private let onCheckUpdates: @MainActor () -> Void
    private var quickItem: NSMenuItem?
    private var selItem: NSMenuItem?
    private var ocrItem: NSMenuItem?

    public init(
        onQuickLookup: @escaping @MainActor () -> Void,
        onSelectionLookup: @escaping @MainActor () -> Void,
        onOCRLookup: @escaping @MainActor () -> Void,
        onOpenSettings: @escaping @MainActor () -> Void,
        onCheckUpdates: @escaping @MainActor () -> Void = {}
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.onQuickLookup = onQuickLookup
        self.onSelectionLookup = onSelectionLookup
        self.onOCRLookup = onOCRLookup
        self.onOpenSettings = onOpenSettings
        self.onCheckUpdates = onCheckUpdates
        super.init()
        configureStatusItem()
    }

    public func updateHotKeyLabels(lookup: String, ocr: String, quickInput: String) {
        let q = HotKeySpec.displayLabel(for: quickInput, fallback: "未设置")
        let s = HotKeySpec.displayLabel(for: lookup, fallback: "未设置")
        let o = HotKeySpec.displayLabel(for: ocr, fallback: "未设置")
        quickItem?.title = "打开查词浮窗 (\(q))"
        selItem?.title = "划词查词 / 翻译 (\(s))"
        ocrItem?.title = "区域截图 OCR（本地识别） (\(o))"
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "character.book.closed.fill", accessibilityDescription: "LexiSnap") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "LS"
            }
            button.toolTip = "LexiSnap 划词词典与 AI 翻译"
        }

        let menu = NSMenu()

        let quickItem = NSMenuItem(title: "打开查词浮窗 (⌥ ⇧ L)", action: #selector(handleQuickLookup), keyEquivalent: "")
        quickItem.target = self
        menu.addItem(quickItem)
        self.quickItem = quickItem

        let selItem = NSMenuItem(title: "划词查词 / 翻译 (⌥ D)", action: #selector(handleSelectionLookup), keyEquivalent: "")
        selItem.target = self
        menu.addItem(selItem)
        self.selItem = selItem

        let ocrItem = NSMenuItem(title: "区域截图 OCR（本地识别） (⌥ ⇧ O)", action: #selector(handleOCRLookup), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)
        self.ocrItem = ocrItem

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置...", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: "检查更新 (GitHub)...", action: #selector(handleCheckUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 LexiSnap", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleQuickLookup() { onQuickLookup() }
    @objc private func handleSelectionLookup() { onSelectionLookup() }
    @objc private func handleOCRLookup() { onOCRLookup() }
    @objc private func handleOpenSettings() { onOpenSettings() }
    @objc private func handleCheckUpdates() { onCheckUpdates() }
    @objc private func handleQuit() { NSApp.terminate(nil) }
}
