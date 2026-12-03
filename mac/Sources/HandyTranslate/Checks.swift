import AppKit
import Network

private struct FixtureRequest: Sendable {
    let method: String
    let path: String
    let body: Data

    var object: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    var model: String { object["model"] as? String ?? "" }
    var stream: Bool { object["stream"] as? Bool ?? false }
}

private final class Loopback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "HandyTranslate.Loopback")
    private let lock = NSLock()
    private var log: [FixtureRequest] = []
    private var running = 0
    private var peak = 0

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.read(connection, existing: Data())
        }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    func endpoint() async throws -> String {
        for _ in 0..<100 {
            if let port = listener.port, port.rawValue != 0 { return "http://127.0.0.1:\(port)/v1/chat/completions" }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MessageError("回环服务未启动")
    }

    var requests: [FixtureRequest] { lock.withLock { log } }
    var maxConcurrent: Int { lock.withLock { peak } }

    private func read(_ connection: NWConnection, existing: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            var all = existing
            if let data { all.append(data) }
            if let request = self.parse(all) { self.respond(connection, request: request) }
            else if !done && all.count < 2_000_000 { self.read(connection, existing: all) }
            else { connection.cancel() }
        }
    }

    private func parse(_ data: Data) -> FixtureRequest? {
        guard let boundary = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headers = String(decoding: data[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let fields = headers.first?.split(separator: " ") ?? []
        guard fields.count >= 2 else { return nil }
        let number = headers.first { $0.lowercased().hasPrefix("content-length:") }?.split(separator: ":").last
        let length = number.flatMap { Int(String($0).trimmed) } ?? 0
        guard data.count - boundary.upperBound >= length else { return nil }
        return FixtureRequest(method: String(fields[0]), path: String(fields[1]),
                              body: Data(data[boundary.upperBound..<(boundary.upperBound + length)]))
    }

    private func respond(_ connection: NWConnection, request: FixtureRequest) {
        let attempt = lock.withLock {
            log.append(request)
            return log.filter { $0.model == request.model }.count
        }
        let response: @Sendable (String) -> Data = { answer in
            try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])
        }
        if request.method == "GET" {
            json(connection, 200, Data(#"{"data":[{"id":"zeta"},{"id":"alpha"},{"id":"alpha"}]}"#.utf8))
            return
        }
        if request.model.hasPrefix("reject-"), let code = Int(request.model.dropFirst(7)) {
            json(connection, request.stream ? code : 200, request.stream ? Data("{}".utf8) : response("普通译文"))
            return
        }
        switch request.model {
        case "fallback", "failed-fallback":
            if request.stream || (request.model == "failed-fallback" && attempt == 2) {
                json(connection, request.stream ? 415 : 500, Data("{}".utf8))
            } else { json(connection, 200, response("普通译文")) }
        case "status429":
            json(connection, 429, Data("{}".utf8))
        case "error":
            if attempt == 1 { json(connection, 500, Data("{}".utf8)) }
            else { json(connection, 200, response("重试成功")) }
        case "split", "cancel", "total", "idle", "vision-fixture":
            let prompt = ((request.object["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])?.first?["text"] as? String
            let first = request.model == "vision-fixture" ? (prompt?.contains("不要翻译") == true ? "Recognized" : "图片") : "你好"
            let second = request.model == "vision-fixture" ? (prompt?.contains("不要翻译") == true ? " source" : "译文") : "，世界"
            if request.model == "idle" { events(connection, chunks: [(1.5, Data("data: [DONE]\n".utf8))]); return }
            let initial = Data("data: {\"choices\":[{\"delta\":{\"content\":\"\(first)\"}}]}\r\n\r\n".utf8)
            let final = Data("data: {\"choices\":[{\"delta\":{\"content\":\"\(second)\"}}]}\n\ndata: [DONE]\n\n".utf8)
            let split = initial.firstIndex { $0 > 127 }.map { $0 + 1 } ?? initial.count / 2
            if request.model == "total" {
                let heartbeat = Data(": ping\n\n".utf8)
                events(connection, chunks: (0..<12).map { _ in (0.10, heartbeat) } + [(0, final)])
            } else {
                events(connection, chunks: [(0, Data(initial[..<split])), (0.03, Data(initial[split...])),
                                             (request.model == "cancel" ? 1.4 : 0.04, final)])
            }
        default:
            if request.model.hasPrefix("parallel-") {
                lock.withLock { running += 1; peak = max(peak, running) }
                queue.asyncAfter(deadline: .now() + 0.14) {
                    self.lock.withLock { self.running -= 1 }
                    self.json(connection, 200, response("译文"))
                }
            } else {
                json(connection, 200, response("普通译文"))
            }
        }
    }

    private func json(_ connection: NWConnection, _ status: Int, _ body: Data) {
        var packet = Data("HTTP/1.1 \(status) Fixture\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func events(_ connection: NWConnection, chunks: [(Double, Data)]) {
        let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: header, completion: .contentProcessed { [weak self] error in
            if error == nil { self?.send(connection, chunks: chunks[...]) }
            else { connection.cancel() }
        })
    }

    private func send(_ connection: NWConnection, chunks: ArraySlice<(Double, Data)>) {
        guard let (delay, bytes) = chunks.first else {
            connection.send(content: Data("0\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        queue.asyncAfter(deadline: .now() + delay) {
            var chunk = Data("\(String(bytes.count, radix: 16))\r\n".utf8)
            chunk.append(bytes)
            chunk.append(Data("\r\n".utf8))
            connection.send(content: chunk, completion: .contentProcessed { error in
                if error == nil { self.send(connection, chunks: chunks.dropFirst()) }
                else { connection.cancel() }
            })
        }
    }
}

private actor Partials {
    var values: [String] = []
    func add(_ value: String) { values.append(value) }
}

@MainActor
enum Checks {
    private struct Report {
        let name: String
        var count = 0
        mutating func check(_ condition: Bool, _ description: String) throws {
            guard condition else { throw MessageError(description) }
            count += 1
            print("通过 \(count) · \(description)")
        }
        func finish() { print("\(name) · \(count)/\(count) 通过") }
    }

    static func selfTest() async throws {
        var report = Report(name: "--self-test")
        let settings = Settings()
        try report.check(settings.StreamOutput && settings.Ocr.Provider == "vision"
                         && settings.Services.first?.Model == Builtin.text && settings.Ocr.Model == Builtin.vision, "出厂默认值")
        for (source, expected) in [("Hello world", "简体中文"), ("中文", "English"),
                                   ("hello 中文", "English"), ("a b c 中", "简体中文"),
                                   ("これは漢字", "简体中文"), ("한국어", "简体中文"), ("𠀀", "English")] {
            try report.check(settings.resolveTarget(source) == expected, "目标语言 · " + source)
        }
        var custom = settings
        custom.PrimaryLanguage = "Italiano"
        try report.check(custom.resolveTarget("中文") == "Italiano（如果原文已是 Italiano，则翻译为 English）", "非中文主要语言使用条件提示")
        for url in ["https://example.com/v1/chat/completions", "http://localhost:8765/x", "http://[::1]/x", "http://127.2.3.4/x"] {
            try report.check((try? ChatAPI.endpoint(url)) != nil, "允许接口 " + url)
        }
        for url in ["http://example.com/x", "http://127.example.com/x", "https://u:p@example.com/x",
                    "https://example.com/x?q=1", "https://example.com/#frag", "/v1/chat/completions"] {
            try report.check((try? ChatAPI.endpoint(url)) == nil, "拒绝接口 " + url)
        }
        let modelsURL = try ChatAPI.modelsEndpoint("https://example.com/V1/chat/completions/")
        try report.check(modelsURL.path == "/V1/models" && (try? ChatAPI.modelsEndpoint("https://example.com/x")) == nil, "模型列表地址")
        for bad in [#"{"Services":null}"#, #"{"Ocr":null}"#, #"{"Services":[{"SystemPrompt":null}]}"#, #"{"HistoryView":"all"}"#] {
            try report.check((try? JSONDecoder().decode(Settings.self, from: Data(bad.utf8))) == nil, "拒绝损坏的配置")
        }
        try report.check(OCR.joinCJK("字　 字\t字\n这 是 一 款 ， 好") == "字字字\n这是一款，好"
            && OCR.joinCJK("　字　 Hello world 你好 API 안녕 하세요") == "　字　 Hello world 你好 API 안녕 하세요",
            "离线识别清理中日韩标点附近空格，保留换行与韩文词间距")
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"Ocr":{"Provider":"rapidocr","Endpoint":"","Model":""}}"#.utf8))
        try report.check(old.Ocr.Provider == "apple" && old.Ocr.Endpoint == Builtin.endpoint && old.StreamOutput, "旧设置兼容")
        let data = try JSONEncoder().encode(Translation(ServiceName: "A", Text: "B", elapsed: 30, first: 6))
        try report.check(!String(decoding: data, as: UTF8.self).contains("elapsed"), "历史排除当次耗时")

        var parser = EventReader()
        let sse = Data("data: {\"choices\":[{\"delta\":{\"content\":\"你好🧪\"}}]}\r\n\r\ndata: [DONE]\n\n".utf8)
        for byte in sse { _ = try parser.feed(Data([byte])) }
        let parsed = try parser.result()
        try report.check(parsed == "你好🧪" && parser.finished, "事件流逐字节、跨读取 UTF-8 与 CRLF")

        let loop = try Loopback()
        defer { loop.stop() }
        let endpoint = try await loop.endpoint()
        let chat = ChatAPI()
        func ask(_ model: String, stream: Bool = true, client: ChatAPI? = nil, partial: ChatAPI.Partial? = nil) async throws -> ChatAnswer {
            try await (client ?? chat).ask(endpoint: endpoint, reference: "",
                body: ChatBody(model: model, messages: [ChatMessage(role: "user", text: "Fixture")]), stream: stream, partial: partial)
        }
        let plain = try await ask("plain", stream: false)
        try report.check(plain.text == "普通译文" && plain.first == nil && loop.requests.last?.stream == false, "普通 HTTP 与流式开关关闭")
        let parts = Partials()
        let streamed = try await ask("split", partial: { await parts.add($0) })
        let observed = await parts.values
        try report.check(streamed.text == "你好，世界" && streamed.first != nil && observed == ["你好", "你好，世界"], "HTTP 流实时增量与首字时间")
        for status in [400, 404, 405, 406, 415, 422, 501] {
            let model = "reject-\(status)"
            let result = try await ask(model)
            try report.check(result.text == "普通译文" && loop.requests.filter { $0.model == model }.map(\.stream) == [true, false],
                             "HTTP \(status) 正确回退")
        }
        let fallback = try await ask("fallback")
        let remembers = await chat.streamRefused(endpoint, model: "fallback")
        try report.check(fallback.text == "普通译文" && fallback.first == nil && remembers, "流式拒绝后普通请求回退")
        _ = try await ask("fallback")
        try report.check(loop.requests.filter { $0.model == "fallback" }.map(\.stream) == [true, false, false], "运行期记忆按接口与模型生效")
        _ = try? await ask("failed-fallback")
        let rememberedFailed = await chat.streamRefused(endpoint, model: "failed-fallback")
        _ = try await ask("failed-fallback")
        try report.check(!rememberedFailed && loop.requests.filter { $0.model == "failed-fallback" }.map(\.stream) == [true, false, true, false], "普通请求失败后不记忆回退")
        let busy = await errorText { _ = try await ask("status429") }
        try report.check(busy.contains("HTTP 429") && loop.requests.filter { $0.model == "status429" }.count == 1, "429 保留提示并且不回退")
        let ids = try await chat.models(endpoint: endpoint, key: "")
        try report.check(ids == ["alpha", "zeta"] && loop.requests.last?.path == "/v1/models", "读取、排序并去重模型")
        let idle = await errorText { _ = try await ask("idle", client: ChatAPI(idle: 0.28, total: 3)) }
        try report.check(idle == "请求超时", "无数据超时")
        let total = await errorText { _ = try await ask("total", client: ChatAPI(idle: 0.5, total: 0.36)) }
        try report.check(total == "请求超时", "持续有数据时仍执行总时限")
        let blocks = MarkdownContent.blocks("## Title\n- **item**\n\n| A | B |\n| - | :-: |\n| 1 | 2 |\n```\ncode\n```")
        try report.check(blocks.contains(.table([["A", "B"], ["1", "2"]], [.leading, .center]))
                          && blocks.contains(.code("code")) && blocks.contains(.list("•", "**item**", 0)), "Markdown 表格、代码块、列表")
        try report.check(MarkdownContent.plainText("**说明：**以下为示例。") == "说明：以下为示例。", "中文标点相邻的 Markdown 强调")
        try report.check(["東京都です", "한국어", "中文", "Привет", "Hi"].map(Workspace.speechLanguage)
            == ["ja-JP", "ko-KR", "zh-CN", "ru-RU", "en-US"], "按原文或译文选择系统朗读语言")
        let namespace = Keychain.namespace + ".self-test." + UUID().uuidString
        let sample = "synthetic-" + UUID().uuidString
        let reference = try Keychain.save(sample, namespace: namespace)
        defer { Keychain.remove(reference, namespace: namespace) }
        let saved = try Keychain.read(reference, namespace: namespace)
        try report.check(saved == sample && reference != sample, "钥匙串测试专用条目写入和读取")
        let removed = Keychain.remove(reference, namespace: namespace)
        try report.check(removed && (try? Keychain.read(reference, namespace: namespace)) == nil, "钥匙串测试专用条目删除")
        report.finish()
    }

    static func interactionTest() async throws {
        var report = Report(name: "--interaction-test")
        let loop = try Loopback()
        defer { loop.stop() }
        let endpoint = try await loop.endpoint()
        var value = Settings()
        value.Services = [Service(Name: "失败示例", Endpoint: endpoint, Model: "error"),
                          Service(Name: "流式示例", Endpoint: endpoint, Model: "split")]
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".handytranslate-test-" + UUID().uuidString, isDirectory: true)
        defer { if FileManager.default.fileExists(atPath: directory.path) { try? FileManager.default.removeItem(at: directory) } }
        let store = DataStore(directory: directory)
        let model = Workspace(settings: value, store: store)
        model.source = "Example source"
        model.translate()
        try report.check(model.busy, "翻译入口进入忙碌状态")
        for action in [{ model.clipboard() }, { model.capture(translate: true) },
                       { model.capture(translate: false) }, { model.openImage() }] {
            model.status = ""
            action()
            try report.check(model.status == "请等待当前任务完成" && model.busy, "忙碌时工具栏操作给出等待提示")
        }
        try await until { !model.busy }
        try report.check(model.cards.count == 2 && model.cards.contains { $0.result.timing?.contains("首字") == true }
                         && model.status == "1 个服务失败",
                         "正式流式卡片与独立失败卡片（\(model.status)，\(model.cards.map { $0.result.Error ?? $0.result.timing ?? $0.result.Text })，收到 \(loop.requests.count) 个请求）")
        guard let index = model.cards.firstIndex(where: { $0.result.Error != nil }) else { throw MessageError("找不到失败卡片") }
        let id = model.cards[index].id
        model.retry(id)
        try await until { !model.busy }
        try report.check(model.cards[index].id == id && model.cards[index].result.Text == "重试成功"
                         && model.history.count == 1 && model.history[0].Results.contains { $0.Text == "重试成功" }
                         && loop.requests.filter { $0.model == "split" }.count == 1, "单卡原位重试并在同一历史项更新")
        model.loadHistory()
        try report.check(model.history[0].Results.contains { $0.Text == "重试成功" }, "重试更新已落盘的历史 JSON")
        let historyId = model.history[0].id
        model.editHistory { items in
            if let index = items.firstIndex(where: { $0.id == historyId }) { items[index].Favorite = true }
        }
        model.loadHistory()
        try report.check(model.history[0].Favorite, "收藏写入并重新读取")
        model.fold(id)
        let folded = model.cards[index].folded
        model.fold(id)
        try report.check(folded && !model.cards[index].folded, "结果折叠与展开")
        model.dismiss(id)
        try report.check(model.cards[index].dismissed && model.cards.count == 2, "关闭指定卡片")
        model.settings.Services = [Service(Name: "取消示例", Endpoint: endpoint, Model: "cancel")]
        model.translate()
        try await until { model.cards.first?.result.Text == "你好" }
        try report.check(model.cards.first?.generating == true, "等待中显示增量文字")
        model.cancelOrHide()
        try await until { !model.busy }
        try report.check(model.status == "已取消" && model.cards.first?.cancelled == true && model.cards.first?.result.Text == "你好",
                         "取消时保留已到文字并标记")
        model.settings.Services = (0..<9).map { Service(Name: "服务 \($0)", Endpoint: endpoint, Model: "parallel-\($0)") }
        model.translate()
        try await until { !model.busy }
        try report.check(loop.maxConcurrent == 4 && model.cards.count == 9, "九个服务以最多四个并行运行")
        model.settings.Services = (0..<13).map { Service(Name: "服务 \($0)", Endpoint: endpoint) }
        let before = loop.requests.count
        model.translate()
        try report.check(!model.busy && model.status.contains("12") && loop.requests.count == before, "拒绝启用超过十二个服务")

        model.settings.Ocr.Endpoint = endpoint
        model.settings.Ocr.Model = "vision-fixture"
        let fixture = NSImage(size: NSSize(width: 460, height: 110), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            ("Handy Translate" as NSString).draw(at: CGPoint(x: 22, y: 27), withAttributes: [
                .font: NSFont.systemFont(ofSize: 42), .foregroundColor: NSColor.black
            ])
            return true
        }
        guard let tiff = fixture.tiffRepresentation else { throw MessageError("无法生成 OCR 测试图片") }
        let png = try Images.png(tiff)
        var englishOCR = OCRSettings(Provider: "apple")
        englishOCR.Language = "en-US"
        let text = try await OCR.recognize(png, settings: englishOCR, chat: model.chat, stream: false)
        try report.check(text.contains("Handy Translate"), "Apple Vision 实际识别合成图片")
        model.image(png, translate: true)
        try await until { !model.busy }
        let vision = loop.requests.filter { $0.model == "vision-fixture" }
        let sentImages = vision.allSatisfy { request in
            let messages = request.object["messages"] as? [[String: Any]]
            let pieces = messages?.first?["content"] as? [[String: Any]]
            let image = pieces?.last?["image_url"] as? [String: String]
            return image?["url"]?.hasPrefix("data:image/png;base64,") == true && request.stream
        }
        try report.check(vision.count == 2 && sentImages && model.source == "Recognized source" &&
            model.cards.first?.result.Text == "图片译文" && model.cards.first?.result.first != nil &&
            model.cards.first?.service == nil, "图片翻译与原文识别并行流式，图片卡片没有重试服务")
        model.settings.Services = [Service(Name: "文本", Endpoint: endpoint, Model: "plain")]
        model.settings.Ocr.TranslateImage = false
        model.image(png, translate: true)
        try await until { !model.busy && model.cards.first?.result.Text == "普通译文" }
        try report.check(loop.requests.last?.model == "plain" && model.source == "Recognized source",
                         "关闭直接图片翻译后识别原文，再交给文本服务")
        let spoken = String(repeating: "This is a muted speech test. ", count: 8)
        model.say(spoken, id: "sample", markdown: false, volume: 0)
        try report.check(model.speaking == "sample", "系统语音启动后显示停止按钮")
        try await Task.sleep(for: .milliseconds(200))
        model.say(spoken, id: "sample", markdown: false, volume: 0)
        try report.check(model.speaking == nil, "再次点击停止朗读")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Clipboard fixture", forType: .string)
        model.clipboard(pasteboard)
        try await until { !model.busy }
        try report.check(model.source == "Clipboard fixture" && model.cards.first?.result.Text == "普通译文",
                         "隔离剪贴板文字直接翻译")
        let count = loop.requests.count
        pasteboard.clearContents()
        model.clipboard(pasteboard)
        try report.check(model.source.isEmpty && count == loop.requests.count, "空剪贴板清空原文，不重发")
        model.clear()
        try report.check(model.source.isEmpty && model.cards.isEmpty && model.status.isEmpty, "清除恢复空状态")
        report.finish()
    }

    static func smoke() async throws {
        var report = Report(name: "--smoke")
        NSApp.setActivationPolicy(.accessory)
        let desktop = DesktopApp(store: nil, integrate: true)
        defer { desktop.finish() }
        desktop.start()
        try await Task.sleep(for: .milliseconds(250))
        try report.check(desktop.mainWindow?.isVisible == true && desktop.mainWindow?.standardWindowButton(.closeButton) != nil,
                         "AppKit 主窗口和原生窗口按钮")
        try report.check(desktop.model.conflicts.isEmpty, "Carbon 五个全局快捷键已注册")
        let duplicate = Hotkeys { _ in }
        defer { duplicate.stop() }
        try report.check(duplicate.conflicts == Set(Shortcut.allCases), "重复注册标为被占用")
        guard let window = desktop.mainWindow else { throw MessageError("主窗口未打开") }
        let server = try Loopback()
        defer { server.stop() }
        let endpoint = try await server.endpoint()
        let model = desktop.model
        model.settings.SaveHistory = false
        model.settings.Services = [Service(Name: "交互检查", Endpoint: endpoint, Model: "error")]
        model.source = "Example text"
        // Post local window events only. No global input injection or system permissions.
        func click(_ x: CGFloat, _ top: CGFloat) async throws {
            let location = NSPoint(x: x, y: window.frame.height - top)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw MessageError("无法生成窗口事件") }
                NSApp.postEvent(event, atStart: false)
            }
            try await Task.sleep(for: .milliseconds(160))
        }
        try await click(744, 213)
        try await until { !model.busy && model.cards.first?.result.Error != nil }
        try report.check(server.requests.count == 1, "点击翻译按钮触发回环请求")
        try await click(120, 340)
        try await until { !model.busy && model.cards.first?.result.Text == "重试成功" }
        try report.check(server.requests.count == 2, "点击失败卡片正文完成原位重试")
        try await click(110, 302)
        try report.check(model.cards.first?.folded == true, "点击结果标题折叠")
        model.settings.Services[0].Model = "status429"
        try await click(744, 213)
        try await until { !model.busy && model.cards.first?.result.Error != nil }
        try await click(768, 303)
        try report.check(model.cards.first?.dismissed == true && server.requests.count == 3, "点击关闭按钮只关闭失败卡片")
        desktop.showHistory()
        desktop.showSettings()
        try report.check(NSApp.windows.contains { $0.title == "设置 · 随手译" && $0.isVisible } &&
                         NSApp.windows.contains { $0.title == "历史与收藏 · 随手译" && $0.isVisible }, "历史和设置窗口实际显示")
        desktop.mainWindow?.performClose(nil)
        try report.check(desktop.mainWindow?.isVisible == false, "关闭主窗口")
        desktop.showMain()
        try report.check(desktop.mainWindow?.isVisible == true, "菜单栏应用可重新显示主窗口")
        report.finish()
    }

    static func benchFrames() -> [Data] {
        let unit = Array(("好用的翻译工具应当在后台安静待命，不打断阅读与写作的节奏。"
            + "当用户选中一段长文或技术文档、按下快捷键时，客户端建立流式连接并逐步呈现译文，"
            + "同时保持低内存占用与极低的处理器开销，使排版、滚动与复制始终顺畅自然。\n\n"))
        let chars = (0..<16650).map { unit[$0 % unit.count] }
        var frames: [Data] = []
        frames.reserveCapacity(3433)
        var pos = 0
        for index in 0..<3432 {
            let step = index < 2922 ? 5 : 4
            let piece = String(chars[pos..<(pos + step)])
            pos += step
            let json = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": piece]]]])
            var sse = Data("data: ".utf8)
            sse.append(json)
            sse.append(Data("\n\n".utf8))
            var chunk = Data("\(String(sse.count, radix: 16))\r\n".utf8)
            chunk.append(sse)
            chunk.append(Data("\r\n".utf8))
            frames.append(chunk)
        }
        let done = Data("data: [DONE]\n\n".utf8)
        frames.append(Data("\(String(done.count, radix: 16))\r\ndata: [DONE]\n\n\r\n0\r\n\r\n".utf8))
        return frames
    }

    static func benchSSEServer() async throws {
        let frames = benchFrames()
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let queue = DispatchQueue(label: "HandyTranslate.BenchSSE")
        let listener = try NWListener(using: parameters)
        let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n".utf8)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, error in
                guard error == nil else { connection.cancel(); return }
                connection.send(content: header, completion: .contentProcessed { sendError in
                    guard sendError == nil else { connection.cancel(); return }
                    @Sendable func step(_ idx: Int, _ deadline: DispatchTime) {
                        guard idx < frames.count else { connection.cancel(); return }
                        let next = idx < 3432 ? deadline + .milliseconds(5) : deadline
                        queue.asyncAfter(deadline: next) {
                            connection.send(content: frames[idx], completion: .contentProcessed { err in
                                if err == nil { step(idx + 1, next) } else { connection.cancel() }
                            })
                        }
                    }
                    step(0, .now())
                })
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        for _ in 0..<200 {
            if let port = listener.port, port.rawValue != 0 {
                FileHandle.standardOutput.write(Data("ENDPOINT http://127.0.0.1:\(port)/v1/chat/completions\n".utf8))
                try await Task.sleep(for: .seconds(3600))
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MessageError("SSE 基准服务未启动")
    }

    static func benchStream(_ externalEndpoint: String?) async throws {
        var child: Process?
        let endpoint: String
        if let externalEndpoint {
            endpoint = externalEndpoint
        } else {
            let proc = Process()
            let pipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            proc.arguments = ["--bench-sse-server"]
            proc.standardOutput = pipe
            try proc.run()
            child = proc
            var line = Data()
            while !line.contains(10) {
                let byte = pipe.fileHandleForReading.readData(ofLength: 1)
                if byte.isEmpty { throw MessageError("SSE 子进程提前退出") }
                line.append(byte)
            }
            let text = String(decoding: line, as: UTF8.self).trimmed
            guard text.hasPrefix("ENDPOINT ") else { throw MessageError("无法读取 SSE 地址") }
            endpoint = String(text.dropFirst(9)).trimmed
        }
        defer { child?.terminate() }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ht-bench-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        NSApp.setActivationPolicy(.accessory)
        let desktop = DesktopApp(store: DataStore(directory: directory), integrate: false)
        defer { desktop.finish() }
        desktop.start()
        guard let window = desktop.mainWindow else { throw MessageError("主窗口未打开") }
        let model = desktop.model
        model.settings.StreamOutput = true
        model.settings.SaveHistory = true
        model.settings.Services = [Service(Name: "Index-Translate-9B", Endpoint: endpoint, Model: "Index-Translate-9B")]
        model.source = "Long streaming benchmark fixture source text."
        try await Task.sleep(for: .milliseconds(250))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        func toMs(_ tv: timeval) -> Double { Double(tv.tv_sec) * 1000.0 + Double(tv.tv_usec) / 1000.0 }
        var r0 = rusage()
        getrusage(RUSAGE_SELF, &r0)
        let wall0 = ContinuousClock.now

        let location = NSPoint(x: 744, y: window.frame.height - 213)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw MessageError("无法生成点击事件") }
            NSApp.postEvent(event, atStart: false)
        }
        let deadline = ContinuousClock.now + .seconds(120)
        while !model.busy {
            guard ContinuousClock.now < deadline else { throw MessageError("翻译未启动") }
            try await Task.sleep(for: .milliseconds(5))
        }
        while model.busy || model.cards.first?.generating == true {
            guard ContinuousClock.now < deadline else { throw MessageError("流式基准超时") }
            try await Task.sleep(for: .milliseconds(50))
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        var r1 = rusage()
        getrusage(RUSAGE_SELF, &r1)
        let wallMs = milliseconds(wall0.duration(to: .now))
        let count = model.cards.first?.result.Text.count ?? 0
        guard count == 16650, model.cards.first?.result.Error == nil else {
            throw MessageError("译文字数异常：\(count)，错误：\(model.cards.first?.result.Error ?? "无")")
        }
        let userMs = toMs(r1.ru_utime) - toMs(r0.ru_utime)
        let sysMs = toMs(r1.ru_stime) - toMs(r0.ru_stime)
        print(String(format: "BENCH_STREAM cpu_ms=%.2f user_ms=%.2f sys_ms=%.2f wall_ms=%d chars=%d deltas=3432",
                     userMs + sysMs, userMs, sysMs, wallMs, count))
    }

    private static func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw MessageError("等待交互状态超时") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func errorText(_ run: () async throws -> Void) async -> String {
        do { try await run(); return "" }
        catch { return error.localizedDescription }
    }
}
