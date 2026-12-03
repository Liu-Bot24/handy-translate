import AppKit
import ApplicationServices
import Carbon
import ScreenCaptureKit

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
    var label: String {
        switch self {
        case .selection: "⌥Q"
        case .capture: "⌥W"
        case .input: "⌥E"
        case .captureOCR: "⌥R"
        case .clipboard: "⌥C"
        }
    }
    var key: UInt32 {
        switch self {
        case .selection: UInt32(kVK_ANSI_Q)
        case .capture: UInt32(kVK_ANSI_W)
        case .input: UInt32(kVK_ANSI_E)
        case .captureOCR: UInt32(kVK_ANSI_R)
        case .clipboard: UInt32(kVK_ANSI_C)
        }
    }
}

@MainActor
final class Hotkeys {
    private static let signature: OSType = 0x484E4459
    private var handler: EventHandlerRef?
    private var keys: [EventHotKeyRef] = []
    private(set) var conflicts: Set<Shortcut> = []
    let action: (Shortcut) -> Void

    init(action: @escaping (Shortcut) -> Void) {
        self.action = action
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
        guard status == noErr else { conflicts = Set(Shortcut.allCases); return }
        for shortcut in Shortcut.allCases {
            var reference: EventHotKeyRef?
            let result = RegisterEventHotKey(shortcut.key, UInt32(optionKey),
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

@MainActor
enum SelectionReader {
    static func read() async throws -> String {
        guard AXIsProcessTrusted() else {
            throw MessageError("请在系统设置中授予随手译辅助功能权限，或复制后按 ⌥C 翻译")
        }
        guard let owner = NSWorkspace.shared.frontmostApplication, owner.processIdentifier != getpid() else { return "" }
        let application = AXUIElementCreateApplication(owner.processIdentifier)
        if let focused = attribute(application, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let element = unsafeDowncast(focused, to: AXUIElement.self)
            if attribute(element, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole { return "" }
            if let text = attribute(element, kAXSelectedTextAttribute) as? String, !text.trimmed.isEmpty { return text }
        }
        let modifiers: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl, .maskShift]
        for _ in 0..<50 where !CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == owner.processIdentifier else { return "" }
        let board = NSPasteboard.general
        let before = board.changeCount
        // Copying replaces the clipboard, so go on only if all of it can be put back.
        var snapshot: [[(NSPasteboard.PasteboardType, Data)]] = []
        for item in board.pasteboardItems ?? [] {
            var values: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { throw MessageError("无法读取选中文字，请复制后按 ⌥C 翻译") }
                values.append((type, data))
            }
            snapshot.append(values)
        }
        guard board.changeCount == before else { return "" }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else {
            throw MessageError("无法读取选中文字，请复制后按 ⌥C 翻译")
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(owner.processIdentifier)
        up.postToPid(owner.processIdentifier)
        for _ in 0..<40 {
            // Finish a copy already posted, including restoring its pasteboard after cancellation.
            try? await Task.sleep(for: .milliseconds(20))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == owner.processIdentifier else { return "" }
            let changed = board.changeCount
            if changed == before { continue }
            guard changed == before + 1 else { return "" }
            let text = board.string(forType: .string) ?? ""
            guard board.changeCount == changed else { return "" }
            let items = snapshot.map { values in
                let item = NSPasteboardItem()
                for (type, data) in values { item.setData(data, forType: type) }
                return item
            }
            board.clearContents()
            if !items.isEmpty { board.writeObjects(items) }
            try Task.checkCancellation()
            return text
        }
        try Task.checkCancellation()
        return ""
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }
}

@MainActor
final class ScreenSelection {
    private struct Snapshot {
        let frame: CGRect
        let image: CGImage
        var scale: CGFloat { CGFloat(image.width) / frame.width }
    }

    private var windows: [SelectionWindow] = []
    private var snapshots: [Snapshot] = []
    private var continuation: CheckedContinuation<CGRect?, Never>?
    private var selection = CGRect.zero
    private var anchor: CGPoint?
    private var cursor = NSEvent.mouseLocation

    static func capture() async throws -> Data? {
        let overlay = ScreenSelection()
        return try await overlay.run()
    }

    private func run() async throws -> Data? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let display = content.displays.first(where: { $0.displayID == id.uint32Value }) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
            configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            snapshots.append(Snapshot(frame: screen.frame, image: image))
        }
        try Task.checkCancellation()
        guard !snapshots.isEmpty else { throw MessageError("没有可截图的屏幕") }
        let region = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                if Task.isCancelled { finish(nil); return }
                for snapshot in snapshots {
                    let window = SelectionWindow(contentRect: snapshot.frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.setFrame(snapshot.frame, display: false)
                    window.level = .screenSaver
                    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                    window.acceptsMouseMovedEvents = true
                    window.isReleasedWhenClosed = false
                    let view = SelectionView(frame: CGRect(origin: .zero, size: snapshot.frame.size))
                    view.owner = self
                    view.image = snapshot.image
                    view.scale = snapshot.scale
                    window.contentView = view
                    window.makeFirstResponder(view)
                    window.orderFrontRegardless()
                    windows.append(window)
                }
                NSApp.activate(ignoringOtherApps: true)
                (windows.first { $0.frame.contains(cursor) } ?? windows.first)?.makeKey()
            }
        } onCancel: {
            Task { @MainActor in self.finish(nil) }
        }
        try Task.checkCancellation()
        guard let region else { return nil }
        return try crop(region)
    }

    private func crop(_ region: CGRect) throws -> Data {
        let visible = snapshots.filter { $0.frame.intersects(region) }
        guard let scale = visible.map(\.scale).max(),
              let context = CGContext(data: nil, width: Int(ceil(region.width * scale)),
                                      height: Int(ceil(region.height * scale)), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MessageError("无法保存图片")
        }
        context.scaleBy(x: scale, y: scale)
        for snapshot in visible {
            context.draw(snapshot.image, in: snapshot.frame.offsetBy(dx: -region.minX, dy: -region.minY))
        }
        guard let image = context.makeImage() else { throw MessageError("无法保存图片") }
        return try Images.png(image)
    }

    private func begin() {
        anchor = NSEvent.mouseLocation
        update()
    }

    private func update() {
        cursor = NSEvent.mouseLocation
        if let anchor {
            selection = CGRect(x: min(cursor.x, anchor.x), y: min(cursor.y, anchor.y),
                               width: abs(cursor.x - anchor.x), height: abs(cursor.y - anchor.y))
        }
        for window in windows { window.contentView?.needsDisplay = true }
    }

    private func release() {
        update()
        if selection.width >= 3, selection.height >= 3 { finish(selection) }
        else {
            anchor = nil
            selection = .zero
            update()
        }
    }

    private func finish(_ result: CGRect?) {
        for window in windows { window.orderOut(nil); window.close() }
        windows.removeAll()
        continuation?.resume(returning: result)
        continuation = nil
    }

    private final class SelectionWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    private final class SelectionView: NSView {
        weak var owner: ScreenSelection?
        var image: CGImage?
        var scale: CGFloat = 1
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func mouseMoved(with event: NSEvent) { owner?.update() }
        override func mouseDown(with event: NSEvent) { owner?.begin() }
        override func mouseDragged(with event: NSEvent) { owner?.update() }
        override func mouseUp(with event: NSEvent) { owner?.release() }
        override func rightMouseDown(with event: NSEvent) { owner?.finish(nil) }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == kVK_Escape { owner?.finish(nil) }
            else { super.keyDown(with: event) }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let owner, let image, let window, let context = NSGraphicsContext.current?.cgContext else { return }
            context.draw(image, in: bounds)
            let frame = window.frame
            let region = owner.selection.offsetBy(dx: -frame.minX, dy: -frame.minY)
            let mask = CGMutablePath()
            mask.addRect(bounds)
            if !region.isEmpty, bounds.intersects(region) { mask.addRect(bounds.intersection(region)) }
            context.addPath(mask)
            context.setFillColor(NSColor(srgbRed: 0.03, green: 0.04, blue: 0.07, alpha: 0.47).cgColor)
            context.drawPath(using: .eoFill)
            let accent = NSColor(srgbRed: 0.36, green: 0.51, blue: 1, alpha: 1)
            let local = CGPoint(x: owner.cursor.x - frame.minX, y: owner.cursor.y - frame.minY)
            if region.isEmpty {
                if bounds.contains(local) { pill("拖动选择区域 · Esc 取消", at: CGPoint(x: local.x + 18, y: local.y - 40)) }
            } else {
                context.setStrokeColor(accent.cgColor)
                context.setLineWidth(1.5)
                context.stroke(region)
                for x in [region.minX, region.maxX] {
                    for y in [region.minY, region.maxY] {
                        let handle = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                        context.setFillColor(NSColor.white.cgColor)
                        context.fillEllipse(in: handle)
                        context.strokeEllipse(in: handle)
                    }
                }
                if bounds.contains(local) {
                    let text = "\(Int(region.width * scale)) × \(Int(region.height * scale))"
                    pill(text, at: CGPoint(x: region.minX, y: region.maxY + 8))
                }
            }
        }

        private func pill(_ text: String, at point: CGPoint) {
            let label = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white
            ])
            let size = label.size()
            let origin = CGPoint(x: max(8, min(point.x, bounds.width - size.width - 28)),
                                 y: max(8, min(point.y, bounds.height - size.height - 18)))
            NSColor.black.withAlphaComponent(0.86).setFill()
            NSBezierPath(roundedRect: CGRect(origin: origin, size: CGSize(width: size.width + 20, height: size.height + 8)),
                         xRadius: 11, yRadius: 11).fill()
            label.draw(at: CGPoint(x: origin.x + 10, y: origin.y + 4))
        }
    }
}
