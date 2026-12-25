import AppKit
import ApplicationServices
import Carbon

public struct SelectionCaptureResult: Sendable {
    public let text: String
    public let sourceApp: String?
    public let accessibilityDenied: Bool
    public let skippedBusy: Bool
    public let secureInputBlocked: Bool
    public let uncertainSource: Bool

    public init(
        text: String,
        sourceApp: String?,
        accessibilityDenied: Bool = false,
        skippedBusy: Bool = false,
        secureInputBlocked: Bool = false,
        uncertainSource: Bool = false
    ) {
        self.text = text
        self.sourceApp = sourceApp
        self.accessibilityDenied = accessibilityDenied
        self.skippedBusy = skippedBusy
        self.secureInputBlocked = secureInputBlocked
        self.uncertainSource = uncertainSource
    }
}

/// Captures currently selected text across macOS apps:
/// 1) Primary: Accessibility API (`kAXSelectedTextAttribute`) - zero side effects, instant, timeout-protected.
/// 2) Fallback: Waits for Option modifier release, safely snapshots the user's entire pasteboard,
///    synthesizes isolated Cmd+C via `.privateState`, reads text, and restores the previous pasteboard contents.
@MainActor
public final class SelectionCaptureService {
    private var isCapturing: Bool = false

    public init() {}

    public func captureSelection() async -> SelectionCaptureResult {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceApp = frontApp?.localizedName
        let expectedPID = frontApp?.processIdentifier

        // Serialize captures so rapid double ⌥D never overlaps and corrupts the user's pasteboard snapshot.
        guard !isCapturing else {
            return SelectionCaptureResult(
                text: "",
                sourceApp: sourceApp,
                accessibilityDenied: false,
                skippedBusy: true
            )
        }

        // Never capture or auto-upload when macOS Secure Event Input (password fields, 1Password, sudo) is active
        if IsSecureEventInputEnabled() {
            return SelectionCaptureResult(
                text: "",
                sourceApp: sourceApp,
                secureInputBlocked: true
            )
        }

        guard PermissionChecker.isAccessibilityGranted(prompt: false) else {
            return SelectionCaptureResult(
                text: "",
                sourceApp: sourceApp,
                accessibilityDenied: true,
                skippedBusy: false
            )
        }

        isCapturing = true
        defer { isCapturing = false }

        switch readViaAccessibility() {
        case .text(let axText):
            return SelectionCaptureResult(text: axText, sourceApp: sourceApp)
        case .secureField:
            return SelectionCaptureResult(
                text: "",
                sourceApp: sourceApp,
                secureInputBlocked: true
            )
        case .emptyConfirmed:
            // Native text input explicitly reported an empty CFRange selection; skip Cmd+C fallback
            // so editors like VS Code / Cursor do not copy the entire current line.
            return SelectionCaptureResult(text: "", sourceApp: sourceApp)
        case .unsupported:
            let fallback = await readViaSafeClipboardFallback(expectedPID: expectedPID)
            if fallback.uncertainSource {
                return SelectionCaptureResult(
                    text: "",
                    sourceApp: sourceApp,
                    uncertainSource: true
                )
            }
            if let clipText = fallback.text,
               !clipText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return SelectionCaptureResult(text: clipText, sourceApp: sourceApp)
            }
            return SelectionCaptureResult(text: "", sourceApp: sourceApp)
        }
    }

    private enum AXSelectionOutcome {
        case text(String)
        case secureField
        case emptyConfirmed
        case unsupported
    }

    private func isSecureAXElement(_ element: AXUIElement) -> Bool {
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole == (kAXSecureTextFieldSubrole as String) {
            return true
        }
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXSecureTextField" {
            return true
        }
        return false
    }

    private func readViaAccessibility() -> AXSelectionOutcome {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.35)

        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return .unsupported
        }

        let focusedElement = unsafeDowncast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(focusedElement, 0.35)

        if isSecureAXElement(focusedElement) {
            return .secureField
        }

        var selectedRef: CFTypeRef?
        let selErr = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedRef
        )
        if selErr == .success,
           let text = selectedRef as? String,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .text(text)
        }

        // Inspect AXSelectedTextRange:
        // - If length > 0, try AXStringForRange.
        // - If length == 0 AND role is a true text control (AXTextArea / AXTextField / AXComboBox),
        //   treat as confirmed empty selection so we do not trigger whole-line Cmd+C in editors.
        // - For AXWebArea / AXGroup (e.g. Chrome/Electron without manual AX enabled), keep falling back to safe Cmd+C.
        var rangeRef: CFTypeRef?
        let rangeErr = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        )
        if rangeErr == .success,
           let rangeRef,
           CFGetTypeID(rangeRef) == AXValueGetTypeID() {
            let axValue = unsafeDowncast(rangeRef, to: AXValue.self)
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetType(axValue) == .cfRange,
               AXValueGetValue(axValue, .cfRange, &cfRange) {
                if cfRange.length == 0 {
                    var roleRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(focusedElement, kAXRoleAttribute as CFString, &roleRef) == .success,
                       let role = roleRef as? String,
                       role == (kAXTextAreaRole as String)
                        || role == (kAXTextFieldRole as String)
                        || role == (kAXComboBoxRole as String) {
                        return .emptyConfirmed
                    }
                    return .unsupported
                }

                var strRef: CFTypeRef?
                let paramErr = AXUIElementCopyParameterizedAttributeValue(
                    focusedElement,
                    kAXStringForRangeParameterizedAttribute as CFString,
                    rangeRef,
                    &strRef
                )
                if paramErr == .success,
                   let text = strRef as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return .text(text)
                }
            }
        }

        return .unsupported
    }

    private struct SavedPasteboardItem {
        let typesAndData: [(NSPasteboard.PasteboardType, Data)]
    }

    private func snapshotPasteboard(_ pb: NSPasteboard) -> [SavedPasteboardItem] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            let pairs: [(NSPasteboard.PasteboardType, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return SavedPasteboardItem(typesAndData: pairs)
        }
    }

    private func restorePasteboard(_ pb: NSPasteboard, snapshot: [SavedPasteboardItem]) {
        pb.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.compactMap { saved in
            guard !saved.typesAndData.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in saved.typesAndData {
                item.setData(data, forType: type)
            }
            return item
        }
        if !items.isEmpty {
            pb.writeObjects(items)
        }
    }

    private func waitForOptionModifierRelease() async {
        // Wait briefly (up to ~180ms in 15ms steps) for Option to release so target apps
        // never interpret synthesized Cmd+C as Option+Cmd+C (e.g. Safari/Chrome Inspector).
        for _ in 0..<12 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if !flags.contains(.maskAlternate) {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    private struct ClipboardFallbackResult {
        let text: String?
        let uncertainSource: Bool
    }

    private func isFrontmostApp(_ expectedPID: pid_t?) -> Bool {
        guard let expectedPID else { return true }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedPID
    }

    private func restorePasteboardIfUnchanged(
        _ pb: NSPasteboard,
        expectedChangeCount: Int,
        snapshot: [SavedPasteboardItem]
    ) {
        // Only restore if the user has not copied newer content in the meantime.
        guard pb.changeCount == expectedChangeCount else { return }
        restorePasteboard(pb, snapshot: snapshot)
    }

    private func readViaSafeClipboardFallback(expectedPID: pid_t?) async -> ClipboardFallbackResult {
        await waitForOptionModifierRelease()

        // Abort if user switched apps or entered a secure field while waiting for Option release
        if IsSecureEventInputEnabled() || !isFrontmostApp(expectedPID) {
            return ClipboardFallbackResult(text: nil, uncertainSource: true)
        }

        let pb = NSPasteboard.general
        let snapshot = snapshotPasteboard(pb)
        let beforeCount = pb.changeCount

        sendCommandC()

        // Poll up to ~300ms (15 x 20ms) for slow apps (Electron / Word / Remote Desktop)
        var captured: String?
        var capturedChangeCount: Int?
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(20))
            if !isFrontmostApp(expectedPID) {
                // User switched app mid-capture: do NOT trust any clipboard change and do NOT overwrite user's new copy
                return ClipboardFallbackResult(text: nil, uncertainSource: true)
            }
            if pb.changeCount != beforeCount {
                capturedChangeCount = pb.changeCount
                captured = pb.string(forType: .string)
                break
            }
        }

        if let expectedCount = capturedChangeCount {
            try? await Task.sleep(for: .milliseconds(35))
            restorePasteboardIfUnchanged(pb, expectedChangeCount: expectedCount, snapshot: snapshot)
            return ClipboardFallbackResult(text: captured, uncertainSource: false)
        }

        // One extra grace check so late clipboard writes are still captured and restored cleanly.
        try? await Task.sleep(for: .milliseconds(120))
        if !isFrontmostApp(expectedPID) {
            return ClipboardFallbackResult(text: nil, uncertainSource: true)
        }
        if pb.changeCount != beforeCount {
            let lateCount = pb.changeCount
            captured = pb.string(forType: .string)
            try? await Task.sleep(for: .milliseconds(35))
            restorePasteboardIfUnchanged(pb, expectedChangeCount: lateCount, snapshot: snapshot)
            return ClipboardFallbackResult(text: captured, uncertainSource: false)
        }

        return ClipboardFallbackResult(text: nil, uncertainSource: false)
    }

    private func sendCommandC() {
        let source = CGEventSource(stateID: .privateState)
        let cKeyCode = CGKeyCode(kVK_ANSI_C)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: cKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: cKeyCode, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
