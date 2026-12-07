import AppKit
import SwiftUI

@MainActor
enum UIRenders {
    static func render(_ directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var settings = Settings()
        settings.SaveHistory = false
        settings.SecondaryLanguage = "Tiếng Việt"
        settings.Services = [
            Service(Name: "翻译服务 A（示例）", Endpoint: "https://example.com/v1/chat/completions"),
            Service(Name: "翻译服务 B（示例）", Endpoint: "https://example.org/v1/chat/completions")
        ]
        settings.Ocr.Provider = "apple"
        // Four services for the model picker: two ticked, one enabled but unticked, one disabled.
        var picked = settings
        picked.Services += [Service(Name: "翻译服务 C（示例）", Endpoint: "https://example.net/v1/chat/completions", Selected: false),
                            Service(Name: "翻译服务 D（示例）", Enabled: false, Endpoint: "https://example.com/v1/chat/completions")]
        var markdown = settings
        markdown.MarkdownSource = true
        markdown.MarkdownResults = true

        let source = "Good tools should make everyday work easier.\nSelect a sentence, press a shortcut, and keep your focus."
        let results = [
            Translation(ServiceName: settings.Services[0].Name, Text: "好用的工具应该让日常工作更轻松。\n选中一句话，按下快捷键，继续专注当前任务。", elapsed: 842),
            Translation(ServiceName: settings.Services[1].Name, Text: "好的工具能简化日常工作。\n只需选中文字、按下快捷键，就能在不中断思路的情况下获得翻译。", elapsed: 1537)
        ]
        let markdownSource = "## Release notes\n- **Faster** startup, *smaller* package\n- Press `⌘↩` to translate"
        let markdownResults = [
            Translation(ServiceName: settings.Services[0].Name, Text: """
            ## 更新说明

            **说明：**以下为示例。

            1. **启动更快**，*安装包更小*
            2. 按 `⌘↩` 翻译，等待 10~20 秒
               - 嵌套项 ~~已删除~~

            > 引用：保持专注。

            | 快捷键 | 功能 |
            | --- | :---: |
            | ⌃⇧Q | 划词翻译 |
            | ⌃⇧W | 截图翻译 |

            ```
            code block 代码
            ```

            详见 [文档](https://example.com/docs)。
            """),
            Translation(ServiceName: settings.Services[1].Name, Text: "第一行\n第二行（单个换行保留）")
        ]
        let date = ISO8601DateFormatter().date(from: "2026-10-21T14:30:00+08:00")!
        let entries = [
            HistoryEntry(Time: date, Source: source, Target: "简体中文", Results: results, Favorite: true),
            HistoryEntry(Time: date.addingTimeInterval(-1200), Source: "这是界面示例，不会读取或修改历史记录。", Target: "English",
                         Results: [Translation(ServiceName: results[0].ServiceName, Text: "This is a UI sample. It does not read or modify history.")])
        ]
        let markdownEntries = [HistoryEntry(Time: date, Source: markdownSource, Target: "简体中文", Results: markdownResults)]
        let long = (1...12).map { "第 \($0) 段：好用的工具应该让日常工作更轻松，选中一句话，按下快捷键，继续专注当前任务。" }.joined(separator: "\n")
        let folded = [
            Translation(ServiceName: results[0].ServiceName, Text: long, elapsed: 3749),
            Translation(ServiceName: results[1].ServiceName, Text: long, elapsed: 28920),
            Translation(ServiceName: "翻译服务 C（示例）", Text: "短结果折叠后保持原样。", elapsed: 610)
        ]

        var count = 0
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            func save<V: View>(_ view: V, _ name: String, _ width: Int, _ height: Int) throws {
                try capture(view, directory.appendingPathComponent(name + suffix + ".png"), width, height, dark)
                count += 1
            }
            func main(_ value: Settings, _ text: String, _ results: [Translation], busy: Bool = false, folds: Set<Int> = []) -> MainView {
                let app = Workspace(settings: value)
                app.source = text
                // Cards carry their service as in the app, so finished ones show the switch button.
                app.cards = results.enumerated().map { index, result in
                    ResultCard(id: String(index), result: result,
                               service: value.Services.first { $0.Name == result.ServiceName } ?? value.Services.first,
                               generating: busy, folded: folds.contains(index))
                }
                app.busy = busy
                app.status = busy ? "正在翻译…" : ""
                return MainView(app: app, fixture: true)
            }
            func history(_ list: [HistoryEntry], mode: String = "both", markdown: Bool = false) -> HistoryView {
                var value = Settings()
                value.MarkdownResults = markdown
                value.HistoryView = mode
                let app = Workspace(settings: value)
                app.history = list
                return HistoryView(app: app, fixture: true, close: {})
            }
            func prefs(_ value: Settings, _ tab: Int, conflict: Bool = false) -> SettingsView {
                let app = Workspace(settings: value)
                if conflict { app.conflicts = [.selection, .clipboard] }
                return SettingsView(app: app, tab: tab, fixture: true, close: {})
            }
            try save(main(settings, source, folded, folds: [0, 2]), "main-folded", 820, 1000)
            try save(main(settings, source, results), "main-results", 820, 660)
            try save(main(markdown, markdownSource, markdownResults), "main-markdown", 820, 1000)
            try save(main(settings, "", []), "main-empty", 820, 660)
            try save(main(settings, source, results), "main-narrow", 520, 660)
            try save(main(settings, source, [], busy: true), "main-busy", 820, 660)
            try save(main(settings, "Example text for failure rendering.",
                          [Translation(ServiceName: "失败状态示例", Text: "", Error: "无法连接服务，请检查网络和接口地址")]),
                     "main-error", 820, 660)
            var looped = results
            looped[1].Text = "好的工具能简化日常工作。只需选中文字、按下快捷键，"
            looped[1].warning = RepetitionGuard.notice
            try save(main(picked, source, looped), "main-loop", 820, 660)
            let menuApp = Workspace(settings: picked)
            try save(ModelMenu(app: menuApp).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Palette(dark ? .dark : .light).surface), "model-menu", 260, 220)
            try save(history(entries), "history", 920, 620)
            try save(history(markdownEntries, markdown: true), "history-markdown", 920, 900)
            try save(history(entries, mode: "target"), "history-target", 920, 620)
            try save(history(entries, mode: "source"), "history-source", 920, 620)
            try save(history([]), "history-empty", 920, 620)
            try save(prefs(settings, 0), "settings-services", 860, 720)
            try save(prefs(settings, 0), "settings-services-actions", 860, 1040)
            try save(prefs(settings, 1), "settings-ocr", 860, 720)
            var local = Settings()
            local.Ocr.Provider = "apple"
            try save(prefs(local, 1), "settings-windows-ocr", 860, 720)
            local.Ocr.Provider = "tesseract"
            try save(prefs(local, 1), "settings-tesseract", 860, 720)
            try save(prefs(Settings(), 1), "settings-vision", 860, 900)
            try save(prefs(settings, 2), "settings-general", 860, 720)
            try save(prefs(settings, 2, conflict: true), "settings-general-conflict", 860, 900)
            try save(prefs(settings, 2), "settings-general-tall", 860, 900)
            func about(_ phase: UpdateState.Phase) -> SettingsView {
                let app = Workspace(settings: settings)
                let offered = AppRelease(version: [9, 9, 9], image: Updater.releasesPage, sha256: String(repeating: "0", count: 64),
                                         size: 1, page: Updater.releasesPage)
                app.updates.setForVerification(phase, release: phase == .ready ? offered : nil)
                return SettingsView(app: app, tab: 3, fixture: true, close: {})
            }
            try save(about(.ready), "settings-about", 860, 720)
            try save(about(.upToDate), "settings-about-current", 860, 720)
        }
        print("通过：\(count) 张离屏窗口截图")
        try menuBarIcon(directory)
        try await windows(directory, settings, source, long)
    }

    /// The menu bar icon beside a system symbol, as tinted on light and dark menu bars, at 1x and 2x.
    private static func menuBarIcon(_ directory: URL) throws {
        let icons = [MenuBarIcon.make(), NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)!,
                     NSImage(systemSymbolName: "translate", accessibilityDescription: nil)!]
        for scale in [1, 2] {
            let width = 120, height = 48
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw MessageError("无法渲染菜单栏图标") }
            bitmap.size = NSSize(width: width, height: height)
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw MessageError("无法渲染菜单栏图标") }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            for (row, dark) in [false, true].enumerated() {
                let band = NSRect(x: 0, y: CGFloat(height - 24 * (row + 1)), width: CGFloat(width), height: 24)
                (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
                band.fill()
                for (index, icon) in icons.enumerated() {
                    let tinted = NSImage(size: icon.size, flipped: false) { rect in
                        icon.draw(in: rect)
                        (dark ? NSColor.white : NSColor.black).setFill()
                        rect.fill(using: .sourceAtop)
                        return true
                    }
                    let origin = NSPoint(x: 10 + CGFloat(index) * 36 + (18 - icon.size.width) / 2, y: band.midY - icon.size.height / 2)
                    tinted.draw(in: NSRect(origin: origin, size: icon.size))
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MessageError("无法编码菜单栏图标") }
            try png.write(to: directory.appendingPathComponent("menubar-icon@\(scale)x.png"), options: .atomic)
        }
    }

    /// The real windows with the system title bar, to check the title row against the window buttons.
    private static func windows(_ directory: URL, _ settings: Settings, _ source: String, _ long: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ht-render-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let desktop = DesktopApp(store: DataStore(directory: folder), integrate: false)
        defer { desktop.finish() }
        desktop.start()
        try desktop.model.setSettings(settings)
        desktop.model.source = source
        desktop.showHistory()
        desktop.showSettings()
        try await Task.sleep(for: .milliseconds(400))
        let names = ["随手译": "window-main", "设置 · 随手译": "window-settings", "历史与收藏 · 随手译": "window-history"]
        var count = 0
        for window in NSApp.windows where window.isVisible {
            guard let name = names[window.title], let frame = window.contentView?.superview else { continue }
            for dark in [false, true] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(150))
                frame.layoutSubtreeIfNeeded()
                frame.displayIfNeeded()
                guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
                    throw MessageError("无法渲染 " + name)
                }
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MessageError("无法编码 " + name) }
                try png.write(to: directory.appendingPathComponent(name + (dark ? "-dark" : "") + ".png"), options: .atomic)
                count += 1
            }
        }
        // Source text taller than its box and results taller than the window, to check that both scroll bars sit in
        // the same right margin (render with -AppleShowScrollBars Always to see them).
        if let main = NSApp.windows.first(where: { $0.title == "随手译" }), let frame = main.contentView?.superview {
            desktop.model.source = long + "\n" + long
            desktop.model.cards = settings.Services.prefix(2).enumerated().map { index, service in
                ResultCard(id: "long\(index)", result: Translation(ServiceName: service.Name, Text: long, elapsed: 1200),
                           service: service, generating: false, folded: false)
            }
            for dark in [false, true] {
                main.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(300))
                frame.layoutSubtreeIfNeeded()
                frame.displayIfNeeded()
                guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { throw MessageError("无法渲染 window-main-long") }
                frame.cacheDisplay(in: frame.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MessageError("无法编码 window-main-long") }
                try png.write(to: directory.appendingPathComponent("window-main-long" + (dark ? "-dark" : "") + ".png"), options: .atomic)
                count += 1
            }
            // The source's and the results' scroll bars both end at the window's right edge, whatever the scroll bar
            // style, and the results keep the width of the card above them.
            let bars = SlimScrollBars.scrollViews(in: frame).compactMap { $0.verticalScroller as? SlimScrollBars.GutterScroller }
            guard bars.count >= 2 else { throw MessageError("主窗口只找到 \(bars.count) 条对齐边距的滚动条") }
            for bar in bars where abs(bar.convert(bar.bounds, to: nil).maxX - frame.bounds.width) > 1 {
                throw MessageError("滚动条没有贴在窗口右边：\(bar.convert(bar.bounds, to: nil))")
            }
            if let results = SlimScrollBars.scrollViews(in: frame).first(where: { !($0.documentView is NSTextView) }),
               let document = results.documentView,
               abs(document.convert(document.bounds, to: nil).maxX - frame.bounds.width) > 1 {
                throw MessageError("结果区内容被滚动条挤窄：\(document.convert(document.bounds, to: nil))")
            }
        }
        guard count == 8 else { throw MessageError("真实窗口截图只有 \(count) 张") }
        print("通过：\(count) 张真实窗口截图")
    }

    private static func capture<V: View>(_ view: V, _ output: URL, _ width: Int, _ height: Int, _ dark: Bool) throws {
        let size = NSSize(width: width, height: height)
        let bounds = NSRect(origin: .zero, size: size)
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let content = view.environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: CGFloat(width), height: CGFloat(height)).ignoresSafeArea()
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        host.frame = bounds
        appearance.performAsCurrentDrawingAppearance {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw MessageError("无法渲染 " + output.lastPathComponent)
        }
        bitmap.size = size
        appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: bounds, to: bitmap) }
        guard let pixels = bitmap.bitmapData,
              (0..<height).allSatisfy({ row in (0..<width).allSatisfy { pixels[row * bitmap.bytesPerRow + $0 * 4 + 3] >= 250 } }),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw MessageError("截图存在透明像素：" + output.lastPathComponent)
        }
        try png.write(to: output, options: .atomic)
        window.contentView = nil
        window.close()
    }
}
