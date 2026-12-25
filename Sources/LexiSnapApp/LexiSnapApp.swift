import AppKit
import Foundation
import LexiSnapBridge

@main
struct LexiSnapEntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--smoke-test") {
            runSmokeTest()
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func runSmokeTest() {
        do {
            let tmpDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("lexisnap_smoke_\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let sampleDB = resolveBundledSampleDB()
            let engine = try LexiSnapEngineClient(dataDir: tmpDir, bundledSampleDB: sampleDB)
            var smokeSettings = try engine.getSettings()
            smokeSettings.vocabFilePath = tmpDir.appendingPathComponent("smoke_vocab.md").path
            try engine.saveSettings(smokeSettings)
            let status = try engine.dictionaryStatus()
            let r1 = try engine.lookupLocal(query: "adopted", sourceApp: "SmokeTest")
            let r2 = try engine.lookupLocal(query: "efficiently", sourceApp: "SmokeTest")

            guard status.available, status.entryCount > 0 else {
                fputs("[SmokeTest] FAILED: dictionary not loaded (sampleDB=\(sampleDB?.path ?? "nil"))\n", stderr)
                exit(1)
            }
            guard r1.dictionary?.lemma == "adopt", r2.dictionary?.matchedWord == "efficient" else {
                fputs("[SmokeTest] FAILED: unexpected lookup results\n", stderr)
                exit(1)
            }

            print("[SmokeTest] OK | dict=\(status.entryCount) entries | adopted->\(r1.dictionary?.lemma ?? "?") (\(r1.dictionary?.elapsedMicros ?? 0)us) | efficiently->\(r2.dictionary?.matchedWord ?? "?") (\(r2.dictionary?.elapsedMicros ?? 0)us)")
            exit(0)
        } catch {
            fputs("[SmokeTest] FAILED: \(error)\n", stderr)
            exit(1)
        }
    }

    static func resolveBundledSampleDB() -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("sample_ecdict.sqlite"),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        let cwdSample = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/sample_ecdict.sqlite")
        if FileManager.default.fileExists(atPath: cwdSample.path) {
            return cwdSample
        }
        return nil
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: LexiSnapEngineClient?
    private var viewModel: LookupViewModel?
    private var panelController: PanelController?
    private var menuBarController: MenuBarController?
    private var hotKeyManager: HotKeyManager?
    private let selectionCapture = SelectionCaptureService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStandardEditMenu()

        let sampleDB = LexiSnapEntryPoint.resolveBundledSampleDB()
        guard let engine = try? LexiSnapEngineClient(bundledSampleDB: sampleDB) else {
            NSApp.terminate(nil)
            return
        }
        self.engine = engine

        let vm = LookupViewModel(engine: engine)
        self.viewModel = vm

        let panel = PanelController(viewModel: vm)
        self.panelController = panel

        let menuBar = MenuBarController(
            onQuickLookup: { [weak self] in self?.openQuickInput() },
            onSelectionLookup: { [weak self] in self?.triggerSelectionLookup() },
            onOCRLookup: { [weak self] in self?.triggerOCRLookup() },
            onOpenSettings: { [weak self] in self?.panelController?.showSettings() },
            onCheckUpdates: { [weak self] in
                guard let self else { return }
                self.viewModel?.selectedSettingsTab = 3
                self.panelController?.showSettings()
                Task { @MainActor in
                    await self.viewModel?.updateService.checkForUpdates()
                }
            }
        )
        menuBar.updateHotKeyLabels(
            lookup: vm.settings.hotkeyLookup,
            ocr: vm.settings.hotkeyOCR,
            quickInput: vm.settings.hotkeyQuickInput
        )
        self.menuBarController = menuBar

        let manager = HotKeyManager(
            lookup: vm.settings.hotkeyLookup,
            ocr: vm.settings.hotkeyOCR,
            quickInput: vm.settings.hotkeyQuickInput
        ) { [weak self] action in
            guard let self else { return }
            switch action {
            case .lookupSelection:
                self.triggerSelectionLookup()
            case .ocrCapture:
                self.triggerOCRLookup()
            case .quickInput:
                self.openQuickInput()
            case .panelDismiss:
                if self.panelController?.isVisible == true {
                    self.panelController?.hide()
                }
            case .panelSaveToVocab:
                if self.panelController?.isVisible == true {
                    self.viewModel?.saveCurrentToVocabInbox()
                }
            }
        }
        self.hotKeyManager = manager
        vm.hotKeyWarnings = manager.registrationWarnings

        vm.onHotKeysChanged = { [weak manager, weak menuBar, weak vm] updated in
            manager?.applyGlobalHotKeys(
                lookup: updated.hotkeyLookup,
                ocr: updated.hotkeyOCR,
                quickInput: updated.hotkeyQuickInput
            )
            vm?.hotKeyWarnings = manager?.registrationWarnings ?? []
            menuBar?.updateHotKeyLabels(
                lookup: updated.hotkeyLookup,
                ocr: updated.hotkeyOCR,
                quickInput: updated.hotkeyQuickInput
            )
        }

        panel.onPanelVisibilityChanged = { [weak manager] isVisible in
            if isVisible {
                manager?.registerPanelHotKeys()
            } else {
                manager?.unregisterPanelHotKeys()
            }
        }
    }

    private func installStandardEditMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsMenuItem = NSMenuItem(title: "偏好设置...", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsMenuItem.target = self
        appMenu.addItem(settingsMenuItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 LexiSnap", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 LexiSnap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettingsFromMenu() {
        panelController?.showSettings()
    }

    private func openQuickInput() {
        panelController?.showNearCursor(activateInput: true)
    }

    private func triggerSelectionLookup() {
        Task { @MainActor in
            let captured = await selectionCapture.captureSelection()
            if captured.skippedBusy {
                return
            }
            if captured.secureInputBlocked {
                viewModel?.sourceApp = captured.sourceApp ?? "LexiSnap"
                viewModel?.showToast("检测到安全密码输入框，已跳过自动取词以保护隐私", isError: false, duration: .seconds(3.0))
                return
            }
            if captured.uncertainSource {
                viewModel?.sourceApp = captured.sourceApp ?? "LexiSnap"
                viewModel?.showToast("取词期间切换了应用，已取消自动查词以防误采剪贴板", isError: false, duration: .seconds(3.0))
                return
            }
            if captured.accessibilityDenied {
                viewModel?.sourceApp = captured.sourceApp ?? "LexiSnap"
                let guidance = "未授予「辅助功能」权限，无法自动读取选中文字。请前往「偏好设置 → 快捷键与权限」开启，或直接在此输入查词。"
                viewModel?.permissionNotice = guidance
                viewModel?.showToast("需要开启辅助功能权限才能全局划词", isError: true, duration: .seconds(4.0))
                panelController?.showNearCursor(activateInput: true)
                return
            }

            let trimmed = captured.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                viewModel?.sourceApp = captured.sourceApp ?? "LexiSnap"
                panelController?.showNearCursor(activateInput: true)
            } else {
                viewModel?.performLookup(text: trimmed, sourceApp: captured.sourceApp)
                panelController?.showNearCursor(activateInput: false)
            }
        }
    }

    private func triggerOCRLookup() {
        viewModel?.runOCRCapture { [weak self] outcome in
            switch outcome {
            case .recognized, .failed:
                self?.panelController?.showNearCursor(activateInput: false)
            case .cancelled:
                break
            }
        }
    }
}
