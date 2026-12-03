import AppKit
import Carbon
import SwiftUI

enum Shortcut: UInt32, CaseIterable, Identifiable {
    case selection = 1, capture, input, captureOCR, clipboard

    var id: UInt32 { rawValue }
    var title: String {
        switch self {
        case .selection: "划词翻译"
        case .capture: "截图翻译"
        case .input: "输入翻译"
        case .captureOCR: "截图 OCR"
        case .clipboard: "剪贴板翻译"
        }
    }
}

/// A global shortcut as saved in settings, e.g. "Ctrl+Q" or "Ctrl+Shift+F2".
struct KeyCombo: Equatable, Sendable {
    let modifiers: UInt32
    let key: String

    private static let modifierNames: [(name: String, mask: UInt32, symbol: String)] = [
        ("Ctrl", UInt32(controlKey), "⌃"), ("Option", UInt32(optionKey), "⌥"),
        ("Shift", UInt32(shiftKey), "⇧"), ("Cmd", UInt32(cmdKey), "⌘"),
    ]
    private static let keyCodes: [String: Int] = {
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H,
                       kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P,
                       kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
                       kVK_ANSI_Y, kVK_ANSI_Z]
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                      kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        var codes: [String: Int] = [:]
        for (index, code) in letters.enumerated() { codes[String(UnicodeScalar(UInt8(65 + index)))] = code }
        for (index, code) in digits.enumerated() { codes[String(index)] = code }
        for (index, code) in functions.enumerated() { codes["F\(index + 1)"] = code }
        return codes
    }()

    init?(modifiers: UInt32, key: String) {
        guard Self.keyCodes[key] != nil else { return nil }
        self.modifiers = modifiers & Self.modifierNames.reduce(0) { $0 | $1.mask }
        self.key = key
    }

    init?(_ text: String) {
        let parts = text.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last else { return nil }
        var mask: UInt32 = 0
        for part in parts.dropLast() {
            guard let modifier = Self.modifierNames.first(where: { $0.name.caseInsensitiveCompare(part) == .orderedSame }),
                  mask & modifier.mask == 0 else { return nil }
            mask |= modifier.mask
        }
        self.init(modifiers: mask, key: last.uppercased())
    }

    /// The key pressed in the shortcut recorder.
    init?(event: NSEvent) {
        guard let key = Self.keyCodes.first(where: { $0.value == Int(event.keyCode) })?.key else { return nil }
        let flags = event.modifierFlags
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        self.init(modifiers: mask, key: key)
    }

    var text: String { (Self.modifierNames.filter { modifiers & $0.mask != 0 }.map(\.name) + [key]).joined(separator: "+") }
    var label: String { Self.modifierNames.filter { modifiers & $0.mask != 0 }.map(\.symbol).joined() + key }
    var keyCode: UInt32 { UInt32(Self.keyCodes[key] ?? 0) }
    /// Shift alone would take the key from ordinary typing everywhere.
    var hasCommandModifier: Bool { modifiers & ~UInt32(shiftKey) != 0 }
}

/// The five global shortcuts; an empty value turns one off.
struct ShortcutSettings: Codable, Sendable, Equatable {
    var Selection = "Ctrl+Shift+Q"
    var Capture = "Ctrl+Shift+W"
    var Input = "Ctrl+Shift+E"
    var CaptureOcr = "Ctrl+Shift+R"
    var Clipboard = "Ctrl+Shift+C"

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        for key in values.allKeys where try values.decodeNil(forKey: key) { throw MessageError("配置文件无效") }
        Selection = try values.decodeIfPresent(String.self, forKey: .Selection) ?? Selection
        Capture = try values.decodeIfPresent(String.self, forKey: .Capture) ?? Capture
        Input = try values.decodeIfPresent(String.self, forKey: .Input) ?? Input
        CaptureOcr = try values.decodeIfPresent(String.self, forKey: .CaptureOcr) ?? CaptureOcr
        Clipboard = try values.decodeIfPresent(String.self, forKey: .Clipboard) ?? Clipboard
    }

    subscript(key: Shortcut) -> String {
        get {
            switch key {
            case .selection: Selection
            case .capture: Capture
            case .input: Input
            case .captureOCR: CaptureOcr
            case .clipboard: Clipboard
            }
        }
        set {
            switch key {
            case .selection: Selection = newValue
            case .capture: Capture = newValue
            case .input: Input = newValue
            case .captureOCR: CaptureOcr = newValue
            case .clipboard: Clipboard = newValue
            }
        }
    }

    func combo(_ key: Shortcut) -> KeyCombo? { KeyCombo(self[key]) }
    /// "⌃⇧Q", or "" when the shortcut is off.
    func label(_ key: Shortcut) -> String { combo(key)?.label ?? "" }
    /// Tooltip suffix such as " (⌃⇧C)".
    func hint(_ key: Shortcut) -> String { combo(key).map { " (\($0.label))" } ?? "" }
    /// How to translate a copied text, for messages when the selection cannot be read.
    var copyHint: String { combo(.clipboard).map { "复制后按 \($0.label) 翻译" } ?? "复制后点「剪贴板翻译」" }

    func validate() throws {
        var seen: [KeyCombo: Shortcut] = [:]
        for key in Shortcut.allCases where !self[key].isEmpty {
            guard let combo = combo(key) else { throw MessageError("\(key.title)的快捷键无效") }
            guard combo.hasCommandModifier else { throw MessageError("\(key.title)的快捷键需要包含 ⌃、⌥ 或 ⌘") }
            if let other = seen[combo] { throw MessageError("\(other.title)和\(key.title)的快捷键相同") }
            seen[combo] = key
        }
    }
}

extension KeyCombo: Hashable {}

@MainActor
final class Hotkeys {
    private static let signature: OSType = 0x484E4459
    private var handler: EventHandlerRef?
    private var keys: [EventHotKeyRef] = []
    private(set) var conflicts: Set<Shortcut> = []
    let action: (Shortcut) -> Void

    init(_ shortcuts: ShortcutSettings, action: @escaping (Shortcut) -> Void) {
        self.action = action
        let active = Shortcut.allCases.compactMap { key in shortcuts.combo(key).map { (key, $0) } }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, let shortcut = Shortcut(rawValue: key.id) else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                if key.signature == Hotkeys.signature { owner.action(shortcut) }
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { conflicts = Set(active.map(\.0)); return }
        for (shortcut, combo) in active {
            var reference: EventHotKeyRef?
            let result = RegisterEventHotKey(combo.keyCode, combo.modifiers,
                EventHotKeyID(signature: Self.signature, id: shortcut.rawValue), GetApplicationEventTarget(), 0, &reference)
            if result == noErr, let reference { keys.append(reference) }
            else { conflicts.insert(shortcut) }
        }
    }

    func stop() {
        for key in keys { UnregisterEventHotKey(key) }
        keys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}

/// Click, then press the new key combination. Delete turns the shortcut off, Esc keeps the old one.
struct ShortcutRecorder: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var value: String
    /// Global shortcuts are paused while recording, or pressing one would run it instead.
    let pause: (Bool) -> Void
    let failure: (String) -> Void
    @StateObject private var recording = Recording()

    final class Recording: ObservableObject {
        @Published var active = false
        var monitor: Any?
    }

    var body: some View {
        let p = Palette(scheme)
        let label = recording.active ? "按下组合键…" : (KeyCombo(value)?.label ?? "未设置")
        Button(action: { recording.active ? stop() : start() }) {
            Text(label).font(.ht(11.5))
                .foregroundStyle(recording.active ? p.accent : (value.isEmpty ? p.faint : p.muted))
                .frame(minWidth: 96).frame(height: 24).padding(.horizontal, 8)
                .background(p.alt, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(recording.active ? p.accent : p.stroke) }
        }
        .buttonStyle(.plain)
        .help("点击后按下新的组合键；Delete 关闭此快捷键，Esc 取消")
        .onDisappear { stop() }
    }

    private func start() {
        failure("")
        pause(true)
        recording.active = true
        recording.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 53: stop()
            case 51, 117: value = ""; stop()
            default:
                guard let combo = KeyCombo(event: event) else { failure("快捷键只能使用字母、数字或 F1–F12"); return nil }
                guard combo.hasCommandModifier else { failure("快捷键需要包含 ⌃、⌥ 或 ⌘"); return nil }
                value = combo.text
                stop()
            }
            return nil
        }
    }

    private func stop() {
        guard recording.active else { return }
        if let monitor = recording.monitor { NSEvent.removeMonitor(monitor) }
        recording.monitor = nil
        recording.active = false
        pause(false)
    }
}
