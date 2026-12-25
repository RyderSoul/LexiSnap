import AppKit
import Carbon
import Foundation

public enum HotKeyAction: UInt32, Sendable {
    case lookupSelection = 1
    case ocrCapture = 2
    case quickInput = 3
    case panelDismiss = 4
    case panelSaveToVocab = 5
}

public struct HotKeySpec: Equatable, Sendable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let canonicalString: String
    public let displayString: String

    private static let keyNameToCode: [String: UInt32] = [
        "a": UInt32(kVK_ANSI_A), "b": UInt32(kVK_ANSI_B), "c": UInt32(kVK_ANSI_C),
        "d": UInt32(kVK_ANSI_D), "e": UInt32(kVK_ANSI_E), "f": UInt32(kVK_ANSI_F),
        "g": UInt32(kVK_ANSI_G), "h": UInt32(kVK_ANSI_H), "i": UInt32(kVK_ANSI_I),
        "j": UInt32(kVK_ANSI_J), "k": UInt32(kVK_ANSI_K), "l": UInt32(kVK_ANSI_L),
        "m": UInt32(kVK_ANSI_M), "n": UInt32(kVK_ANSI_N), "o": UInt32(kVK_ANSI_O),
        "p": UInt32(kVK_ANSI_P), "q": UInt32(kVK_ANSI_Q), "r": UInt32(kVK_ANSI_R),
        "s": UInt32(kVK_ANSI_S), "t": UInt32(kVK_ANSI_T), "u": UInt32(kVK_ANSI_U),
        "v": UInt32(kVK_ANSI_V), "w": UInt32(kVK_ANSI_W), "x": UInt32(kVK_ANSI_X),
        "y": UInt32(kVK_ANSI_Y), "z": UInt32(kVK_ANSI_Z),
        "0": UInt32(kVK_ANSI_0), "1": UInt32(kVK_ANSI_1), "2": UInt32(kVK_ANSI_2),
        "3": UInt32(kVK_ANSI_3), "4": UInt32(kVK_ANSI_4), "5": UInt32(kVK_ANSI_5),
        "6": UInt32(kVK_ANSI_6), "7": UInt32(kVK_ANSI_7), "8": UInt32(kVK_ANSI_8),
        "9": UInt32(kVK_ANSI_9),
        "space": UInt32(kVK_Space), "return": UInt32(kVK_Return),
        "-": UInt32(kVK_ANSI_Minus), "=": UInt32(kVK_ANSI_Equal),
        "[": UInt32(kVK_ANSI_LeftBracket), "]": UInt32(kVK_ANSI_RightBracket),
        ";": UInt32(kVK_ANSI_Semicolon), "'": UInt32(kVK_ANSI_Quote),
        ",": UInt32(kVK_ANSI_Comma), ".": UInt32(kVK_ANSI_Period),
        "/": UInt32(kVK_ANSI_Slash), "`": UInt32(kVK_ANSI_Grave),
        "f1": UInt32(kVK_F1), "f2": UInt32(kVK_F2), "f3": UInt32(kVK_F3),
        "f4": UInt32(kVK_F4), "f5": UInt32(kVK_F5), "f6": UInt32(kVK_F6),
        "f7": UInt32(kVK_F7), "f8": UInt32(kVK_F8), "f9": UInt32(kVK_F9),
        "f10": UInt32(kVK_F10), "f11": UInt32(kVK_F11), "f12": UInt32(kVK_F12)
    ]

    private static let codeToKeyName: [UInt32: String] = {
        var map: [UInt32: String] = [:]
        for (name, code) in keyNameToCode {
            map[code] = name
        }
        return map
    }()

    public static func parse(_ raw: String) -> HotKeySpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: "+").map { String($0).trimmingCharacters(in: .whitespaces) }
        guard let keyPart = parts.last, let keyCode = keyNameToCode[keyPart] else {
            return nil
        }

        var mods: UInt32 = 0
        for token in parts.dropLast() {
            switch token {
            case "cmd", "command", "⌘":
                mods |= UInt32(cmdKey)
            case "ctrl", "control", "⌃":
                mods |= UInt32(controlKey)
            case "opt", "option", "alt", "⌥":
                mods |= UInt32(optionKey)
            case "shift", "⇧":
                mods |= UInt32(shiftKey)
            default:
                return nil
            }
        }

        // Require at least one modifier for non-function keys so normal typing is never captured
        let isFunctionKey = keyPart.hasPrefix("f") && keyPart.count >= 2 && keyPart.dropFirst().allSatisfy(\.isNumber)
        guard mods != 0 || isFunctionKey else { return nil }

        return make(keyCode: keyCode, keyName: keyPart, carbonModifiers: mods)
    }

    public static func from(event: NSEvent) -> HotKeySpec? {
        let keyCode = UInt32(event.keyCode)
        guard let keyName = codeToKeyName[keyCode] else { return nil }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }

        let isFunctionKey = keyName.hasPrefix("f") && keyName.count >= 2 && keyName.dropFirst().allSatisfy(\.isNumber)
        guard mods != 0 || isFunctionKey else { return nil }

        return make(keyCode: keyCode, keyName: keyName, carbonModifiers: mods)
    }

    public static func displayLabel(for raw: String, fallback: String = "未设置") -> String {
        parse(raw)?.displayString ?? fallback
    }

    private static func make(keyCode: UInt32, keyName: String, carbonModifiers: UInt32) -> HotKeySpec {
        var canonTokens: [String] = []
        var dispTokens: [String] = []

        if (carbonModifiers & UInt32(controlKey)) != 0 {
            canonTokens.append("ctrl")
            dispTokens.append("⌃")
        }
        if (carbonModifiers & UInt32(optionKey)) != 0 {
            canonTokens.append("opt")
            dispTokens.append("⌥")
        }
        if (carbonModifiers & UInt32(shiftKey)) != 0 {
            canonTokens.append("shift")
            dispTokens.append("⇧")
        }
        if (carbonModifiers & UInt32(cmdKey)) != 0 {
            canonTokens.append("cmd")
            dispTokens.append("⌘")
        }

        canonTokens.append(keyName)
        let keyDisplay: String = switch keyName {
        case "space": "Space"
        case "return": "↩"
        default: keyName.uppercased()
        }
        dispTokens.append(keyDisplay)

        return HotKeySpec(
            keyCode: keyCode,
            carbonModifiers: carbonModifiers,
            canonicalString: canonTokens.joined(separator: "+"),
            displayString: dispTokens.joined(separator: " ")
        )
    }
}

/// Global macOS hotkey manager using Carbon RegisterEventHotKey (no Input Monitoring permission needed).
/// Supports dynamic user-configured global hotkeys plus temporary panel-active hotkeys (Esc / ⌥S).
@MainActor
public final class HotKeyManager {
    private nonisolated(unsafe) var globalHotKeyRefs: [EventHotKeyRef?] = []
    private nonisolated(unsafe) var panelHotKeyRefs: [EventHotKeyRef?] = []
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private let onTrigger: @MainActor (HotKeyAction) -> Void
    private var panelHotKeysActive: Bool = false

    public private(set) var registrationWarnings: [String] = []

    // Signature 'LXSN'
    private let signature: OSType = 0x4C58534E

    public init(
        lookup: String = "opt+d",
        ocr: String = "opt+shift+o",
        quickInput: String = "opt+shift+l",
        onTrigger: @escaping @MainActor (HotKeyAction) -> Void
    ) {
        self.onTrigger = onTrigger
        installEventHandler()
        applyGlobalHotKeys(lookup: lookup, ocr: ocr, quickInput: quickInput)
    }

    deinit {
        for ref in panelHotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        for ref in globalHotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    public func applyGlobalHotKeys(lookup: String, ocr: String, quickInput: String) {
        for ref in globalHotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        globalHotKeyRefs.removeAll()
        registrationWarnings.removeAll()

        let items: [(String, HotKeyAction, String)] = [
            (lookup, .lookupSelection, "划词查词"),
            (ocr, .ocrCapture, "截图 OCR"),
            (quickInput, .quickInput, "快速输入")
        ]

        for (raw, action, title) in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let spec = HotKeySpec.parse(trimmed) else {
                registrationWarnings.append("\(title)快捷键格式无效：\(raw)")
                continue
            }
            if let ref = registerHotKey(
                keyCode: spec.keyCode,
                modifiers: spec.carbonModifiers,
                action: action,
                label: "\(title) (\(spec.displayString))",
                recordWarning: true
            ) {
                globalHotKeyRefs.append(ref)
            }
        }
    }

    public func registerPanelHotKeys() {
        guard !panelHotKeysActive else { return }
        panelHotKeysActive = true

        // Global Esc while panel is visible -> dismiss even when non-activating panel is not key
        if let escRef = registerHotKey(
            keyCode: UInt32(kVK_Escape),
            modifiers: 0,
            action: .panelDismiss,
            label: "Esc",
            recordWarning: false
        ) {
            panelHotKeyRefs.append(escRef)
        }

        // Global Option + S while panel is visible -> save current word to VOCAB.md inbox
        if let saveRef = registerHotKey(
            keyCode: UInt32(kVK_ANSI_S),
            modifiers: UInt32(optionKey),
            action: .panelSaveToVocab,
            label: "⌥S",
            recordWarning: false
        ) {
            panelHotKeyRefs.append(saveRef)
        }
    }

    public func unregisterPanelHotKeys() {
        guard panelHotKeysActive || !panelHotKeyRefs.isEmpty else { return }
        for ref in panelHotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        panelHotKeyRefs.removeAll()
        panelHotKeysActive = false
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr,
                  hotKeyID.signature == 0x4C58534E,
                  let action = HotKeyAction(rawValue: hotKeyID.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in
                manager.onTrigger(action)
            }
            return noErr
        }

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        if status != noErr {
            let msg = "安装全局快捷键事件处理器失败（OSStatus \(status)）"
            registrationWarnings.append(msg)
            fputs("[HotKeyManager] \(msg)\n", stderr)
        }
    }

    private func registerHotKey(
        keyCode: UInt32,
        modifiers: UInt32,
        action: HotKeyAction,
        label: String,
        recordWarning: Bool
    ) -> EventHotKeyRef? {
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            return ref
        }
        let msg = "全局快捷键 \(label) 注册失败（OSStatus \(status)，可能已被其他应用占用）"
        if recordWarning {
            registrationWarnings.append(msg)
        }
        fputs("[HotKeyManager] \(msg)\n", stderr)
        return nil
    }
}
