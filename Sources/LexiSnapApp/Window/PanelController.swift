import AppKit
import LexiSnapBridge
import SwiftUI

@MainActor
public final class PanelController {
    private let panel: FloatingPanel
    private let viewModel: LookupViewModel
    private var settingsWindow: NSWindow?
    private var previousApp: NSRunningApplication?
    private nonisolated(unsafe) var globalMouseMonitor: Any?
    private nonisolated(unsafe) var globalKeyMonitor: Any?
    private nonisolated(unsafe) var localKeyMonitor: Any?
    private nonisolated(unsafe) var settingsCloseObserver: NSObjectProtocol?

    public var onPanelVisibilityChanged: (@MainActor (Bool) -> Void)?

    public init(viewModel: LookupViewModel) {
        self.viewModel = viewModel
        self.panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 440))

        let rootView = FloatingLookupView(
            viewModel: viewModel,
            onClose: { [weak self] in self?.hide() },
            onOpenSettings: { [weak self] in self?.showSettings() }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = 16
        hostingView.layer?.masksToBounds = true
        panel.contentView = hostingView

        panel.onEscapePressed = { [weak self] in
            self?.hide()
        }

        viewModel.onPinStateChanged = { [weak self] _ in
            self?.syncPanelHotKeys()
        }

        installEventMonitors()
    }

    deinit {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
        if let settingsCloseObserver {
            NotificationCenter.default.removeObserver(settingsCloseObserver)
        }
    }

    public var isVisible: Bool {
        panel.isVisible
    }

    private func syncPanelHotKeys(overrideActive: Bool? = nil) {
        let shouldRegister: Bool
        if let overrideActive {
            shouldRegister = overrideActive
        } else {
            let settingsVisible = settingsWindow?.isVisible ?? false
            shouldRegister = panel.isVisible && !viewModel.isPinned && !settingsVisible
        }
        viewModel.panelGlobalHotKeysActive = shouldRegister
        onPanelVisibilityChanged?(shouldRegister)
    }

    public func showNearCursor(activateInput: Bool = false) {
        let currentFront = NSWorkspace.shared.frontmostApplication
        if let currentFront,
           currentFront.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = currentFront
        }

        if !panel.isVisible || !viewModel.isPinned {
            positionNearCursor()
        }

        if activateInput {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            viewModel.requestInputFocus()
        } else {
            // Show floating panel WITHOUT stealing focus from user's current application
            panel.orderFrontRegardless()
        }

        syncPanelHotKeys()
    }

    public func hide(restoreFocus: Bool = true) {
        viewModel.stopAIStream()
        panel.orderOut(nil)
        syncPanelHotKeys(overrideActive: false)

        let settingsVisible = settingsWindow?.isVisible ?? false
        if restoreFocus && NSApp.isActive && !settingsVisible {
            if let prev = previousApp, !prev.isTerminated {
                NSApp.yieldActivation(to: prev)
                if !prev.activate() {
                    NSApp.hide(nil)
                }
            } else {
                NSApp.hide(nil)
            }
        }
        previousApp = nil
    }

    public func showSettings() {
        // Always notify ViewModel so reused SettingsView refreshes draft + permissions + statuses
        viewModel.notifySettingsOpened()

        // Temporarily release global panel hotkeys (Esc / ⌥S) while Settings is open
        syncPanelHotKeys(overrideActive: false)

        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let settingsView = SettingsView(viewModel: viewModel)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "LexiSnap 偏好设置"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: settingsView)
        self.settingsWindow = window

        settingsCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Wait a tick for window.isVisible to update, or directly check panel + pin state
                if self.panel.isVisible && !self.viewModel.isPinned {
                    self.syncPanelHotKeys(overrideActive: true)
                }
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func positionNearCursor() {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let size = panel.frame.size
        // Offset slightly below-right of cursor so selected text stays visible
        var originX = mouseLocation.x + 14
        var originY = mouseLocation.y - size.height - 16

        if originX + size.width > visible.maxX - 12 {
            originX = mouseLocation.x - size.width - 14
        }
        originX = max(visible.minX + 12, min(originX, visible.maxX - size.width - 12))

        if originY < visible.minY + 12 {
            originY = mouseLocation.y + 18
        }
        originY = max(visible.minY + 12, min(originY, visible.maxY - size.height - 12))

        panel.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func installEventMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible, !self.viewModel.isPinned else { return }
                let clickLoc = NSEvent.mouseLocation
                if !self.panel.frame.contains(clickLoc) {
                    // User clicked into another app: hide without snapping focus back to previousApp
                    self.hide(restoreFocus: false)
                }
            }
        }

        // If the user resumes typing in another app while the floating panel is unpinned and non-key,
        // release the temporary global Esc / ⌥S Carbon hotkeys immediately so Vim / dialogs / typing are never intercepted.
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible, !self.viewModel.isPinned, !self.panel.isKeyWindow else {
                    return
                }
                // Ignore Esc (53) and Option+S (kVK_ANSI_S = 1) which belong to the panel shortcuts themselves
                if keyCode == 53 { return }
                if keyCode == 1 && modifiers == .option { return }
                self.syncPanelHotKeys(overrideActive: false)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, event.window === self.panel else {
                return event
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

            // Escape or Cmd + W -> close floating panel
            if event.keyCode == 53 || (mods == .command && key == "w") {
                self.hide()
                return nil
            }
            // Cmd + S -> save current term to VOCAB.md inbox
            if mods == .command && key == "s" {
                self.viewModel.saveCurrentToVocabInbox()
                return nil
            }
            // Cmd + , -> open settings
            if mods == .command && key == "," {
                self.showSettings()
                return nil
            }
            // Cmd + L or Cmd + F -> focus search input and select all
            if mods == .command && (key == "l" || key == "f") {
                self.viewModel.requestInputFocus()
                DispatchQueue.main.async {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                }
                return nil
            }
            // Cmd + R -> regenerate AI explanation
            if mods == .command && key == "r" {
                self.viewModel.triggerAIExplanation()
                return nil
            }
            // Cmd + P -> toggle pin
            if mods == .command && key == "p" {
                self.viewModel.isPinned.toggle()
                return nil
            }
            // Cmd + Shift + C -> copy full best result (keeps plain Cmd + C for partial text selection)
            if mods == [.command, .shift] && key == "c" {
                self.viewModel.copyBestResult()
                return nil
            }
            // Cmd + E -> speak current word/query
            if mods == .command && key == "e" {
                self.viewModel.speakCurrentWord()
                return nil
            }
            // Cmd + 1..6 -> switch AI mode directly
            if mods == .command, let digit = Int(key), digit >= 1, digit <= AIMode.allCases.count {
                self.viewModel.switchAIMode(AIMode.allCases[digit - 1])
                return nil
            }
            return event
        }
    }
}
