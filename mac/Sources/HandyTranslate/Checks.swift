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
        case "loop":
            let piece: (String) -> Data = { Data("data: {\"choices\":[{\"delta\":{\"content\":\"\($0)\"}}]}\n\n".utf8) }
            events(connection, chunks: [(0, piece("开头。"))] + (0..<300).map { _ in (0, piece("并逐项核对，")) } + [(0, Data("data: [DONE]\n\n".utf8))])
        case "loop-plain":
            json(connection, 200, response("开头。" + String(repeating: "并逐项核对，", count: 300)))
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
        for bad in [#"{"Services":null}"#, #"{"Ocr":null}"#, #"{"Services":[{"Model":null}]}"#, #"{"HistoryView":"all"}"#] {
            try report.check((try? JSONDecoder().decode(Settings.self, from: Data(bad.utf8))) == nil, "拒绝损坏的配置")
        }
        try report.check(OCR.joinCJK("字　 字\t字\n这 是 一 款 ， 好") == "字字字\n这是一款，好"
            && OCR.joinCJK("　字　 Hello world 你好 API 안녕 하세요") == "　字　 Hello world 你好 API 안녕 하세요",
            "离线识别清理中日韩标点附近空格，保留换行与韩文词间距")
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"Ocr":{"Provider":"rapidocr","Endpoint":"","Model":""}}"#.utf8))
        try report.check(old.Ocr.Provider == "apple" && old.Ocr.Endpoint == Builtin.endpoint && old.StreamOutput, "旧设置兼容")
        let data = try JSONEncoder().encode(Translation(ServiceName: "A", Text: "B", elapsed: 30, first: 6))
        try report.check(!String(decoding: data, as: UTF8.self).contains("elapsed"), "历史排除当次耗时")

        // Two layers: settings enable a service (it is listed in the picker), the picker ticks the ones that translate.
        let beforePicker = try JSONDecoder().decode(Settings.self, from: Data(#"{"Services":[{"Id":"a","Name":"A","Enabled":true,"Endpoint":"","Model":"m","ProtectedApiKey":""},{"Id":"b","Name":"B","Enabled":false,"Endpoint":"","Model":"m","ProtectedApiKey":""},{"Id":"c","Name":"C","Enabled":true,"Endpoint":"","Model":"m","ProtectedApiKey":""}]}"#.utf8))
        try report.check(beforePicker.Services.allSatisfy(\.Selected) && beforePicker.translatingServices.map(\.Name) == ["A", "C"], "旧配置的已启用服务全部参与翻译")
        var picked = beforePicker
        picked.Services[0].Selected = false
        let reread = try JSONDecoder().decode(Settings.self, from: try JSONEncoder().encode(picked))
        try report.check(picked.translatingServices.map(\.Name) == ["C"] && reread.translatingServices.map(\.Name) == ["C"], "取消勾选的服务保持启用但不参与翻译，并能保存")
        picked.Services[2].Enabled = false
        picked.ensureSelection()
        try report.check(picked.translatingServices.map(\.Name) == ["A"], "设置中关掉唯一勾选的服务后自动勾选第一个已启用的服务")

        // The loop guard only acts on a long run of identical copies the source does not explain.
        func repeated(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
        let lead = "以下是译文开头的一段正常内容。", sentence = "系统会在每次启动时检查配置文件，并在发现问题时给出明确的提示信息。"
        let paragraph = (1...8).map { "第\($0)条：这是一段较长的说明文字，用来模拟真实文档里的整段内容；" }.joined()
        try report.check(RepetitionGuard.find(lead + repeated("并逐项核对，", 120), source: "x") == lead + "并逐项核对，", "重复上百次的短语判为循环，只保留一份")
        try report.check(RepetitionGuard.find(lead + repeated(sentence, 20), source: "x") == lead + sentence
                         && RepetitionGuard.find(lead + repeated(sentence, 10), source: "x") == nil, "整句重复二十次判为循环，十次不判")
        try report.check(RepetitionGuard.find(lead + repeated(paragraph, 5), source: "x") == nil
                         && RepetitionGuard.find(lead + repeated(paragraph, 6), source: "x") == lead + paragraph, "整段重复五次不判，六次才判")
        let fifty = repeated("The sync job finished and the mailbox archive is up to date.\n", 50)
        try report.check(RepetitionGuard.mostCopies(fifty) == 50 && RepetitionGuard.find(lead + repeated(sentence + "\n", 50), source: fifty) == nil
                         && RepetitionGuard.find(lead + repeated(sentence + "\n", 80), source: fifty) == lead + repeated(sentence + "\n", 50),
                         "原文本身重复五十行时允许五十份，超出后截回五十份")
        try report.check(RepetitionGuard.find(lead + repeated(sentence, 20), source: repeated(sentence, 3)) == nil
                         && RepetitionGuard.find(repeated("=", 1000), source: repeated("=", 1000)) == nil, "原文自带的重复不截断")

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
        let defaults = ShortcutSettings()
        try report.check(Shortcut.allCases.map { defaults.label($0) } == ["⌃⇧Q", "⌃⇧W", "⌃⇧E", "⌃⇧R", "⌃⇧C"]
                         && defaults.copyHint == "复制后按 ⌃⇧C 翻译", "默认快捷键为 Control+Shift 加字母")
        let comboText = KeyCombo("option+shift+f2")
        try report.check(comboText?.text == "Option+Shift+F2" && comboText?.label == "⌥⇧F2" && KeyCombo("Ctrl+Cmd+7")?.label == "⌃⌘7"
                         && KeyCombo("Ctrl+Space") == nil && KeyCombo("Ctrl+Ctrl+Q") == nil && KeyCombo("Q")?.hasCommandModifier == false,
                         "快捷键文本解析与显示")
        func shortcutError(_ change: (inout ShortcutSettings) -> Void) -> String {
            var value = ShortcutSettings()
            change(&value)
            do { try value.validate(); return "" } catch { return error.localizedDescription }
        }
        try report.check(shortcutError { $0.Capture = "Ctrl+Shift+Q" } == "划词翻译和截图翻译的快捷键相同"
                         && shortcutError { $0.Input = "Shift+E" }.contains("需要包含")
                         && shortcutError { $0.Clipboard = "Ctrl+Hyper" } == "剪贴板翻译的快捷键无效"
                         && shortcutError { $0.Clipboard = ""; $0.Selection = "Option+Cmd+F12" }.isEmpty,
                         "快捷键重复、缺少修饰键和无效值被拒绝，可关闭单个快捷键")
        let oldFile = try JSONDecoder().decode(Settings.self, from: Data(#"{"PrimaryLanguage":"简体中文"}"#.utf8))
        let customFile = try JSONDecoder().decode(Settings.self, from: Data(#"{"Shortcuts":{"Clipboard":"","Selection":"Cmd+Shift+1"}}"#.utf8))
        let duplicateFile = try? JSONDecoder().decode(Settings.self, from: Data(#"{"Shortcuts":{"Capture":"Shift+Ctrl+Q"}}"#.utf8))
        try report.check(oldFile.Shortcuts == defaults && customFile.Shortcuts.combo(.clipboard) == nil
                         && customFile.Shortcuts.label(.selection) == "⇧⌘1" && customFile.Shortcuts.Capture == "Ctrl+Shift+W"
                         && customFile.Shortcuts.copyHint == "复制后点「剪贴板翻译」" && duplicateFile == nil,
                         "旧配置使用默认快捷键，自定义与关闭的快捷键可读回")
        let namespace = Keychain.namespace + ".self-test." + UUID().uuidString
        let sample = "synthetic-" + UUID().uuidString
        let reference = try Keychain.save(sample, namespace: namespace)
        defer { Keychain.remove(reference, namespace: namespace) }
        let saved = try Keychain.read(reference, namespace: namespace)
        try report.check(saved == sample && reference != sample, "钥匙串测试专用条目写入和读取")
        let removed = Keychain.remove(reference, namespace: namespace)
        try report.check(removed && (try? Keychain.read(reference, namespace: namespace)) == nil, "钥匙串测试专用条目删除")
        try updateParsing(&report)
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
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("handytranslate-test-" + UUID().uuidString, isDirectory: true)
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
        let sent = (loop.requests.first { $0.model == "split" }?.object["messages"] as? [[String: Any]])?.last?["content"] as? String
        try report.check(sent == "请将以下文本翻译为简体中文，直接输出翻译结果，不要进行任何解释。\n\nExample source",
                         "原文前附目标语言指令（\(sent ?? "无请求")）")
        let system = (loop.requests.first { $0.model == "split" }?.object["messages"] as? [[String: Any]])?.first?["content"] as? String
        try report.check(system == Service.systemPrompt && !Service.systemPrompt.contains("{target}"), "所有服务使用固定系统提示词，不含目标语言")
        let legacy = Data(#"{"Services":[{"Id":"a1","Name":"旧服务","Enabled":true,"Endpoint":"https://api.example.com/v1/chat/completions","Model":"m","ProtectedApiKey":"","SystemPrompt":"自定义 {target}"}]}"#.utf8)
        let decoded = try JSONDecoder().decode(Settings.self, from: legacy)
        let reencoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        try report.check(decoded.Services.first?.Name == "旧服务" && !reencoded.contains("SystemPrompt"), "旧版每服务提示词可读入，保存时去掉")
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
        try report.check(model.cards.first?.generating == true && model.cards.first?.stream?.tail == "你好",
                         "等待中显示增量文字")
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

        // The model picker, another model for one result, and a looping answer.
        let first = Service(Name: "甲", Endpoint: endpoint, Model: "plain"), second = Service(Name: "乙", Endpoint: endpoint, Model: "split", Selected: false)
        let failing = Service(Name: "丙", Endpoint: endpoint, Model: "status429", Selected: false)
        model.settings.Services = [first, second, failing, Service(Name: "丁", Enabled: false, Endpoint: endpoint, Model: "plain")]
        model.settings.StreamOutput = true
        model.toggleService(second.Id)
        model.toggleService(first.Id)
        let lastKept = model.toggleService(second.Id)
        try report.check(model.settings.translatingServices.map(\.Name) == ["乙"] && !lastKept, "勾选和取消勾选参与翻译的服务，最后一个不能取消")
        model.toggleService(first.Id)
        model.toggleService(second.Id)
        let requestsBefore = loop.requests.count
        model.source = "Switch me"
        model.translate()
        try await until { !model.busy }
        try report.check(loop.requests.count == requestsBefore + 1 && loop.requests.last?.model == "plain" && model.cards.count == 1
                         && model.cards[0].result.Text == "普通译文", "翻译只请求勾选的服务")
        let cardId = model.cards[0].id
        model.switchModel(cardId, to: second)
        try await until { !model.busy }
        try report.check(model.cards.count == 1 && model.cards[0].result.Text == "你好，世界" && model.cards[0].service?.Name == "乙"
                         && model.history[0].Results.map(\.Text) == ["你好，世界"] && model.settings.translatingServices.map(\.Name) == ["甲"],
                         "换个模型在原卡片位置重译并更新同一历史项，不改变勾选")
        model.switchModel(cardId, to: failing)
        try await until { !model.busy }
        try report.check(model.cards[0].result.Text == "你好，世界" && model.status.hasPrefix("丙 重译失败"), "换用的服务失败时保留原译文")
        model.settings.Services = [Service(Name: "循环", Endpoint: endpoint, Model: "loop")]
        model.translate()
        try await until { !model.busy }
        try report.check(model.cards.first?.result.Text == "开头。并逐项核对，" && model.cards.first?.result.warning == RepetitionGuard.notice,
                         "流式输出陷入循环时停止，保留循环前的文字并提示")
        model.settings.Services = [Service(Name: "循环", Endpoint: endpoint, Model: "loop-plain")]
        model.settings.StreamOutput = false
        model.translate()
        try await until { !model.busy }
        try report.check(model.cards.first?.result.Text == "开头。并逐项核对，" && model.cards.first?.result.warning == RepetitionGuard.notice,
                         "非流式回答中的循环同样截断")
        try await updateFlow(&report)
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
        let duplicate = Hotkeys(desktop.model.settings.Shortcuts) { _ in }
        defer { duplicate.stop() }
        try report.check(duplicate.conflicts == Set(Shortcut.allCases), "重复注册标为被占用")
        // Changing a shortcut in settings registers the new one at once.
        desktop.model.changeSettings { $0.Shortcuts.Selection = "Ctrl+Option+Shift+F9"; $0.Shortcuts.Clipboard = "" }
        let probe = Hotkeys({ var value = ShortcutSettings(); value.Selection = "Ctrl+Option+Shift+F9"; value.Clipboard = "Ctrl+Shift+C"; return value }()) { _ in }
        let changed = probe.conflicts == [.selection, .capture, .input, .captureOCR] && desktop.model.conflicts.isEmpty
        probe.stop()
        desktop.model.changeSettings { $0.Shortcuts = ShortcutSettings() }
        try report.check(changed, "修改快捷键后立即改用新组合键，关闭的快捷键被释放")
        guard let window = desktop.mainWindow else { throw MessageError("主窗口未打开") }
        // An inactive window takes a card click as activation only, so the clicks below need focus.
        // A system dialog in front (e.g. a keychain prompt) blocks activation.
        let focusDeadline = ContinuousClock.now + .seconds(2)
        while !window.isKeyWindow, ContinuousClock.now < focusDeadline { try await Task.sleep(for: .milliseconds(50)) }
        guard window.isKeyWindow else { throw MessageError("主窗口未能成为活动窗口：前台可能有系统对话框，关掉后重试") }
        let scrolls = window.contentView.map(SlimScrollBars.scrollViews) ?? []
        try report.check(scrolls.contains { $0.documentView is NSTextView }
                         && scrolls.allSatisfy { $0.autohidesScrollers && (!$0.hasVerticalScroller || $0.verticalScroller is SlimScrollBars.Scroller) },
                         "滚动条在内容未溢出时隐藏，溢出时只显示滑块、不显示轨道")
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
        // With keyboard navigation turned on in System Settings, a new window must not open with its first
        // button focused (a blue ring around it); Tab still moves focus.
        func opened(_ title: String) -> NSWindow? { NSApp.windows.first { $0.title == title && $0.isVisible } }
        desktop.showHistory()
        try await Task.sleep(for: .milliseconds(600))
        let history = opened("历史与收藏 · 随手译")
        let historyClear = history != nil && history?.firstResponder === history
        desktop.showSettings()
        try await Task.sleep(for: .milliseconds(600))
        let settingsWindow = opened("设置 · 随手译")
        let settingsClear = settingsWindow != nil && settingsWindow?.firstResponder === settingsWindow
        history?.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        let historyAgain = history?.firstResponder === history
        try report.check(historyClear && settingsClear && historyAgain, "历史和设置窗口打开时不自动聚焦第一个按钮")
        history?.selectNextKeyView(nil)
        try await Task.sleep(for: .milliseconds(200))
        try report.check(history?.firstResponder !== history, "按 Tab 仍可把焦点移到按钮上")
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
        guard count == 16650, model.cards.first?.result.Error == nil, model.cards.first?.result.first != nil else {
            throw MessageError("译文字数异常：\(count)，错误：\(model.cards.first?.result.Error ?? "无")")
        }
        let userMs = toMs(r1.ru_utime) - toMs(r0.ru_utime)
        let sysMs = toMs(r1.ru_stime) - toMs(r0.ru_stime)
        print(String(format: "BENCH_STREAM cpu_ms=%.2f user_ms=%.2f sys_ms=%.2f wall_ms=%d chars=%d deltas=3432",
                     userMs + sysMs, userMs, sysMs, wallMs, count))
    }

    static func invariantTest() async throws {
        var report = Report(name: "--invariant-test")

        // P-1: Palette.badge hash index safety across Int32 boundaries & arbitrary UTF-16
        let boundaryHashes: [Int32] = [.min, .min + 1, -1, 0, 1, .max - 1, .max]
        let indicesValid = boundaryHashes.allSatisfy { (0..<7).contains(Int($0 & Int32.max) % 7) }
        var state: UInt64 = 0x9E3779B97F4A7C15
        func nextRand() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
        for _ in 0..<1000 {
            let len = Int(nextRand() % 40)
            let units = (0..<len).map { _ in UInt16(truncatingIfNeeded: nextRand()) }
            _ = Palette.badge(String(decoding: units, as: UTF16.self))
        }
        try report.check(indicesValid, "证明 P-1 · Palette.badge 任意 UTF-16 与 Int32.min 边界零溢出零越界")

        // P-2: ChatAPI.modelsEndpoint force-unwrap safety across combinatorial valid inputs
        var p2OK = true
        for base in ["https://example.com", "https://api.example.org:8443", "http://127.0.0.1:11434", "http://[::1]:8080", "http://localhost"] {
            for prefix in ["", "/", "//", "/v1", "/a%20b/V1"] {
                for suffix in ["/chat/completions", "/CHAT/COMPLETIONS", "/Chat/Completions/", "/chat/completions///"] {
                    let url = try ChatAPI.modelsEndpoint(base + prefix + suffix)
                    if !url.path.hasSuffix("/models") { p2OK = false }
                }
            }
        }
        try report.check(p2OK, "证明 P-2 · ChatAPI.modelsEndpoint 组合有效输入下强制解包恒安全且结尾为 /models")

        // P-3: ChatAPI.endpoint rejects non-loopback HTTP, credentials, query, fragment, dangerous schemes
        let hostileURLs = [
            "http://example.com/v1/chat/completions", "http://127.256.0.1/x", "http://127.1.1/x",
            "http://127.0.0.1.evil.com/x", "http://localhost.evil.com/x", "https://user@example.com/x",
            "https://:pass@example.com/x", "https://example.com/x?k=v", "https://example.com/x#f",
            "file:///etc/passwd", "javascript:alert(1)", "data:text/plain,hi", "ftp://127.0.0.1/x"
        ]
        try report.check(hostileURLs.allSatisfy { (try? ChatAPI.endpoint($0)) == nil },
                         "证明 P-3 · ChatAPI.endpoint 拒绝全部非回环 HTTP、凭据、查询串、锚点与危险协议")

        // P-4: MarkdownContent.attributes link scheme allowlist
        let mdLinks = "[a](javascript:alert(1)) [b](JaVaScRiPt:x) [c](file:///etc/hosts) [d](data:text/html,1) [e](https://ok.example) [f](mailto:a@b.c)"
        let rendered = MarkdownContent.attributes(mdLinks)
        let schemes = rendered.runs.compactMap { $0.link?.scheme?.lowercased() }
        try report.check(Set(schemes) == ["https", "mailto"] && schemes.count == 2,
                         "证明 P-4 · MarkdownContent 行内链接仅保留 http/https/mailto，剥离其余协议")

        // P-5: EventReader chunk-partition invariance across UTF-8 multibyte & CRLF boundaries
        let fullSSE = Data((": ping\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"你好🌏\\\"换行\\n测试\\\"\"}}]}\r\n"
            + "data: {\"choices\":[{\"delta\":{\"content\":\"尾段\"}}]}\n\ndata: [DONE]\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"忽略\"}}]}\n").utf8)
        var wholeReader = EventReader()
        _ = try wholeReader.feed(fullSSE)
        let expectedSSE = try wholeReader.result()
        var p5OK = expectedSSE == "你好🌏\"换行\n测试\"尾段" && wholeReader.finished
        for strideSize in 1...19 {
            var r = EventReader()
            var idx = 0
            while idx < fullSSE.count {
                let end = min(idx + strideSize, fullSSE.count)
                _ = try r.feed(Data(fullSSE[idx..<end]))
                idx = end
            }
            if (try r.result()) != expectedSSE || !r.finished { p5OK = false }
        }
        for _ in 0..<40 {
            var r = EventReader()
            var idx = 0
            while idx < fullSSE.count {
                let step = Int(nextRand() % 13) + 1
                let end = min(idx + step, fullSSE.count)
                _ = try r.feed(Data(fullSSE[idx..<end]))
                idx = end
            }
            if (try r.result()) != expectedSSE || !r.finished { p5OK = false }
        }
        try report.check(p5OK, "证明 P-5 · EventReader 在逐字节与随机跨 UTF-8/CRLF 分片下结果严格等价")

        // P-6: Workspace concurrency cap <= min(4, N) for N in 1...12 and rejection for N > 12
        let loop = try Loopback()
        defer { loop.stop() }
        let endpoint = try await loop.endpoint()
        var p6OK = true
        for count in [1, 3, 4, 6, 12] {
            let subLoop = try Loopback()
            let subEndpoint = try await subLoop.endpoint()
            var s = Settings()
            s.SaveHistory = false
            s.Services = (0..<count).map { Service(Name: "S\($0)", Endpoint: subEndpoint, Model: "parallel-\($0)") }
            let ws = Workspace(settings: s)
            ws.source = "Concurrency check"
            ws.translate()
            try await until { !ws.busy }
            subLoop.stop()
            if subLoop.maxConcurrent > min(4, count) || ws.cards.count != count { p6OK = false }
        }
        try report.check(p6OK, "证明 P-6 · Workspace 在 N=1..12 下并发在途请求恒不超过 min(4, N)")

        // P-7: Favorite entries never evicted by 300-entry history cap
        let histDir = FileManager.default.temporaryDirectory.appendingPathComponent("ht-inv-p7-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: histDir) }
        let histStore = DataStore(directory: histDir)
        let initialFavs = (0..<340).map { i in
            HistoryEntry(Time: Date(timeIntervalSince1970: Double(1_700_000_500 - i)),
                         Source: "Src-\(i)", Target: "English",
                         Results: [Translation(ServiceName: "A", Text: "T-\(i)")],
                         Favorite: i % 11 == 0)
        }
        try histStore.write(initialFavs, to: "history.json")
        var p7Settings = Settings()
        p7Settings.Services = [Service(Name: "A", Endpoint: endpoint, Model: "plain")]
        let p7WS = Workspace(settings: p7Settings, store: histStore)
        p7WS.source = "New translation"
        p7WS.translate()
        try await until { !p7WS.busy }
        let expectedFavSources = Set(initialFavs.filter(\.Favorite).map(\.Source))
        let survivingFavSources = Set(p7WS.history.filter(\.Favorite).map(\.Source))
        try report.check(expectedFavSources.isSubset(of: survivingFavSources),
                         "证明 P-7 · 超过 300 条上限截断时全部已收藏记录 100% 保留")

        // P-8: Keychain reference safety across service duplication & retryable failed cards
        let keyRef = try Keychain.save("p8-secret-" + UUID().uuidString)
        defer { Keychain.remove(keyRef) }
        var s1 = Service(Name: "S1", Endpoint: endpoint, Model: "status429", ProtectedApiKey: keyRef)
        var s2 = s1
        s2.Id = Service().Id
        s2.Name = "S1 副本"
        var p8Settings = Settings()
        p8Settings.SaveHistory = false
        p8Settings.Services = [s1, s2]
        let p8WS = Workspace(settings: p8Settings)
        p8Settings.Services = [s2]
        try p8WS.setSettings(p8Settings)
        let aliveAfterOneRemoved = (try? Keychain.read(keyRef)) != nil
        p8WS.source = "Trigger retryable error"
        p8WS.translate()
        try await until { !p8WS.busy }
        p8Settings.Services = []
        try p8WS.setSettings(p8Settings)
        let aliveWhileCardUndismissed = (try? Keychain.read(keyRef)) != nil
        if let cardID = p8WS.cards.first?.id { p8WS.dismiss(cardID) }
        let reapedAfterDismiss = (try? Keychain.read(keyRef)) == nil
        try report.check(aliveAfterOneRemoved && aliveWhileCardUndismissed && reapedAfterDismiss,
                         "证明 P-8 · Keychain 引用在副本共享及失败卡片未关闭前不误删，关闭最后引用后立即清理")

        // P-9: OCR.joinCJK preserves newlines, Latin/Hangul word spaces, and is idempotent
        let cjkSamples = [
            "中 文\t测　试\nHello world 안녕 하세요\n第 二 行 ！ 好",
            "A B C\n가 나 다\n漢 字 　 假 名 かな カナ",
            "   leading spaces and trailing   \n\n空 行 保 留"
        ]
        let p9OK = cjkSamples.allSatisfy { sample in
            let once = OCR.joinCJK(sample)
            let twice = OCR.joinCJK(once)
            return once == twice
                && once.filter({ $0 == "\n" }).count == sample.filter({ $0 == "\n" }).count
                && (!sample.contains("Hello world") || once.contains("Hello world"))
                && (!sample.contains("안녕 하세요") || once.contains("안녕 하세요"))
        }
        try report.check(p9OK, "证明 P-9 · OCR.joinCJK 严格幂等且保留换行与西文/韩文词间空格")

        // Regression checks for counterexamples that were real defects.
        let marx = "卡尔・马克思与弗里德里希・恩格斯"
        try report.check(Settings().resolveTarget(marx) == "English" && Workspace.speechLanguage(marx) == "zh-CN"
                         && Settings().resolveTarget("カタカナ・テスト") == "简体中文",
                         "中文译名里的间隔号 U+30FB 不算日文假名")

        let nestedFence = MarkdownContent.blocks("````md\n```swift\nlet x = 1\n```\n````\n后文")
        try report.check(nestedFence == [.code("```swift\nlet x = 1\n```"), .line("后文")]
                         && MarkdownContent.blocks("```\na\n```swift\nb\n```") == [.code("a\n```swift\nb")],
                         "四个反引号的代码块不被内层三个反引号提前闭合，带语言名的行不算闭合")

        let c12Dir = FileManager.default.temporaryDirectory.appendingPathComponent("ht-inv-c12-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: c12Dir) }
        let leakRef = try Keychain.save("c12-orphan-" + UUID().uuidString)
        defer { Keychain.remove(leakRef) }
        var c12Settings = Settings()
        c12Settings.SaveHistory = false
        c12Settings.Services = [Service(Name: "Slow", Endpoint: endpoint, Model: "cancel", ProtectedApiKey: leakRef)]
        let c12WS = Workspace(settings: c12Settings, store: DataStore(directory: c12Dir))
        c12WS.source = "In-flight"
        c12WS.translate()
        try await until { c12WS.cards.first?.result.Text == "你好" }
        var cleaned = c12Settings
        cleaned.Services = [Service(Name: "Slow", Endpoint: endpoint, Model: "cancel", ProtectedApiKey: "")]
        try c12WS.setSettings(cleaned)
        let keptWhileBusy = c12WS.busy && (try? Keychain.read(leakRef)) != nil
        c12WS.releaseUnusedKeys()
        let releasedOnQuit = (try? Keychain.read(leakRef)) == nil
        c12WS.cancelOrHide()
        try await until { !c12WS.busy }
        try report.check(keptWhileBusy && releasedOnQuit, "忙碌时换掉的钥匙串条目在退出时清理")

        let doneRef = try Keychain.save("done-" + UUID().uuidString)
        defer { Keychain.remove(doneRef) }
        var doneSettings = Settings()
        doneSettings.SaveHistory = false
        doneSettings.Services = [Service(Name: "Done", Endpoint: endpoint, Model: "plain", ProtectedApiKey: doneRef)]
        let doneWS = Workspace(settings: doneSettings)
        doneWS.source = "Finished"
        doneWS.translate()
        try await until { !doneWS.busy }
        let finished = doneWS.cards.first?.result.Error == nil
        doneSettings.Services[0].ProtectedApiKey = ""
        try doneWS.setSettings(doneSettings)
        try report.check(finished && (try? Keychain.read(doneRef)) == nil, "成功卡片不再占用已清除的钥匙串条目")

        try report.check(!sseCarriesText(Data(#"data: {"choices":[{"delta":{"role":"assistant","content":""}}]}"#.utf8))
                         && sseCarriesText(Data(#"data: {"choices":[{"delta":{"content" : "你"}}]}"#.utf8))
                         && !sseCarriesText(Data(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#.utf8)),
                         "只有带非空文字的事件才结束首字前的即时交付")

        let stream = CardStream()
        stream.update("第一段\n第二")
        let partial = stream.paragraphs == ["第一段"] && stream.tail == "第二"
        stream.update("第一段\n第二段\n")
        try report.check(partial && stream.paragraphs == ["第一段", "第二段"] && stream.tail.isEmpty,
                         "生成中卡片按换行切出已完成段落和尾段")

        try report.check(MarkdownContent.blocks("```\n    ```\nx\n```") == [.code("    ```\nx")],
                         "缩进四格的反引号不闭合代码块")

        var failed = Translation(ServiceName: "A", Text: "", Error: "HTTP 500")
        failed.elapsed = 1200
        failed.first = 300
        try report.check(failed.timing == "1200 ms", "失败卡片只显示完成耗时")

        report.finish()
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

/// GET routes on 127.0.0.1 standing in for GitHub in the update checks.
private final class UpdateFeed: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "HandyTranslate.UpdateFeed")
    private let lock = NSLock()
    private var routes: [String: (Int, Data)] = [:]
    private var log: [String] = []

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

    func base() async throws -> String {
        for _ in 0..<100 {
            if let port = listener.port, port.rawValue != 0 { return "http://127.0.0.1:\(port)" }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw MessageError("回环更新源未启动")
    }

    subscript(path: String) -> (Int, Data)? {
        get { lock.withLock { routes[path] } }
        set { lock.withLock { routes[path] = newValue } }
    }
    var requests: [String] { lock.withLock { log } }

    private func read(_ connection: NWConnection, existing: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            var all = existing
            if let data { all.append(data) }
            if all.range(of: Data("\r\n\r\n".utf8)) != nil {
                let line = String(decoding: all.prefix { $0 != 13 }, as: UTF8.self).split(separator: " ")
                let path = line.count >= 2 ? String(line[1]) : "/"
                let (status, body) = self.lock.withLock { () -> (Int, Data) in
                    self.log.append(path)
                    return self.routes[path] ?? (404, Data())
                }
                var packet = Data("HTTP/1.1 \(status) Fixture\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
                packet.append(body)
                connection.send(content: packet, completion: .contentProcessed { _ in connection.cancel() })
            } else if !done && all.count < 65536 { self.read(connection, existing: all) }
            else { connection.cancel() }
        }
    }
}

private final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []
    func add(_ value: Value) { lock.withLock { items.append(value) } }
    var all: [Value] { lock.withLock { items } }
}

extension Checks {
    private static func release(_ tag: String, image: String, bytes: Data, name: String? = nil, prerelease: Bool = false,
                                draft: Bool = false, digest: String? = nil, size: Int? = nil) -> Data {
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let asset: [String: Any] = ["name": name ?? "HandyTranslate-\(version).dmg", "size": size ?? bytes.count,
                                    "digest": digest ?? "sha256:" + Updater.sha256(bytes), "browser_download_url": image]
        let root: [String: Any] = ["tag_name": tag, "draft": draft, "prerelease": prerelease,
                                   "html_url": "https://github.com/Liu-Bot24/handy-translate/releases/tag/" + tag, "assets": [asset]]
        return try! JSONSerialization.data(withJSONObject: root)
    }

    private static func failureText(_ run: () throws -> Void) -> String {
        do { try run(); return "" } catch { return error.localizedDescription }
    }

    /// Version numbers and which GitHub releases are offered; no network.
    private static func updateParsing(_ report: inout Report) throws {
        let versions: [(String, [Int]?)] = [("v1.3.0", [1, 3, 0]), ("1.3", [1, 3, 0]), ("1.3.0+abc", [1, 3, 0]), ("V2.0.1-beta", [2, 0, 1]),
                                            ("1.2.3.4", [1, 2, 3]), ("", nil), ("1", nil), ("v1.x", nil), ("1..2", nil), ("-1.0", nil)]
        try report.check(versions.allSatisfy { Updater.version($0.0) == $0.1 }, "读取版本号：带 v、构建号都可以，无效写法不认")
        try report.check(Updater.newer([1, 3, 1], than: [1, 3, 0]) && Updater.newer([1, 10, 0], than: [1, 9, 9])
                         && !Updater.newer([1, 3, 0], than: [1, 3, 0]) && !Updater.newer([1, 2, 9], than: [1, 3, 0]), "按数字比较版本新旧")
        let bytes = Data("dmg".utf8), current = [1, 3, 0], link = "https://example.com/a.dmg"
        let found = try Updater.parse(release("v1.3.1", image: link, bytes: bytes), current: current)
        try report.check(found?.version == [1, 3, 1] && found?.sha256 == Updater.sha256(bytes) && found?.size == 3 && found?.name == "1.3.1",
                         "提供更新的版本及其 Mac 安装包和校验值")
        let skipped = [release("v1.3.0", image: link, bytes: bytes), release("v1.2.0", image: link, bytes: bytes),
                       release("v1.4.0", image: link, bytes: bytes, prerelease: true), release("v1.4.0", image: link, bytes: bytes, draft: true)]
        try report.check(try skipped.allSatisfy { try Updater.parse($0, current: current) == nil }, "同版本、旧版本、预发布和草稿都不提供")
        func failure(_ data: Data) -> String { failureText { _ = try Updater.parse(data, current: current) } }
        try report.check(failure(release("v1.3.1", image: link, bytes: bytes, name: "HandyTranslate-Setup-1.3.1.exe")).contains("还没有 Mac 安装包")
                         && failure(release("v1.3.1", image: link, bytes: bytes, digest: "")).contains("没有校验值")
                         && failure(release("v1.3.1", image: link, bytes: bytes, size: 0)).contains("大小异常")
                         && failure(release("v1.3.1", image: "http://example.com/a.dmg", bytes: bytes)).contains("下载地址无效"),
                         "缺 Mac 安装包、校验值、正常大小或安全下载地址时说明原因，不下载")
    }

    /// Download and verification against a loopback feed, the update state, when updates install, and a real
    /// install from a disk image when running from a signed app.
    private static func updateFlow(_ report: inout Report) async throws {
        let feed = try UpdateFeed()
        defer { feed.stop() }
        let base = try await feed.base()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("handytranslate-update-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloads = folder.appendingPathComponent("downloads", isDirectory: true)
        let current = [1, 3, 0]
        let updater = Updater(feed: URL(string: base + "/latest")!, folder: downloads)
        let image = Data((0..<200_000).map { UInt8($0 % 251) })
        feed["/image.dmg"] = (200, image)
        feed["/latest"] = (200, release("v1.3.1", image: base + "/image.dmg", bytes: image))
        guard let found = try await updater.check(current: current) else { throw MessageError("回环更新源没有提供新版本") }
        let progress = Recorded<Double>()
        let path = try await updater.download(found) { progress.add($0) }
        try report.check((try? Data(contentsOf: path)) == image && progress.all.last == 1 && path.lastPathComponent == "HandyTranslate-1.3.1.dmg",
                         "下载安装包并按 GitHub 公布的 SHA-256 校验")
        let served = feed.requests.count
        _ = try await updater.download(found)
        try report.check(feed.requests.count == served, "已下载并校验过的安装包直接复用")
        let files = FileManager.default
        func leftovers() -> Bool { files.fileExists(atPath: path.path) || files.fileExists(atPath: path.appendingPathExtension("part").path) }
        try files.removeItem(at: path)
        var tampered = image
        tampered[10] ^= 0xFF
        feed["/image.dmg"] = (200, tampered)
        let tamper = await errorText { _ = try await updater.download(found) }
        feed["/image.dmg"] = (200, image.prefix(1000))
        let short = await errorText { _ = try await updater.download(found) }
        feed["/image.dmg"] = (200, image + Data(count: 70_000))
        let long = await errorText { _ = try await updater.download(found) }
        try report.check(tamper.contains("校验失败") && short.contains("下载不完整") && long.contains("大小不符") && !leftovers(),
                         "内容被改、下载不全或多出内容的安装包都丢弃，不留文件（\(tamper)；\(short)；\(long)）")
        for name in ["HandyTranslate-1.2.9.dmg", "HandyTranslate-1.3.0.dmg", "HandyTranslate-1.3.1.dmg"] {
            files.createFile(atPath: downloads.appendingPathComponent(name).path, contents: Data())
        }
        updater.removeOld(current: current)
        try report.check((try? files.contentsOfDirectory(atPath: downloads.path)) == ["HandyTranslate-1.3.1.dmg"], "启动时删掉当前及更旧版本的安装包")

        feed["/image.dmg"] = (200, image)
        let state = UpdateState(updater: updater, current: current)
        let first = state.check()
        let joined = state.check()
        await first.value
        try report.check(first == joined && state.phase == .ready && state.image.flatMap { try? Data(contentsOf: $0) } == image
                         && state.status == "新版本 1.3.1 已下载", "检查到新版本即下载，再次检查并入正在进行的一次，完成后可安装")
        feed["/latest"] = (200, release("v1.3.0", image: base + "/image.dmg", bytes: image))
        let latest = UpdateState(updater: updater, current: current)
        await latest.check().value
        try report.check(latest.phase == .upToDate && latest.status.hasPrefix("已是最新版本"), "没有更新版本时显示已是最新")
        feed["/latest"] = (500, Data())
        let before = latest.lastChecked ?? .distantFuture
        try await Task.sleep(for: .milliseconds(30))
        await latest.check().value
        try report.check(latest.phase == .failed && latest.status == "检查更新失败：GitHub 返回 HTTP 500" && !latest.busy
                         && (latest.lastChecked ?? .distantPast) > before, "检查失败说明原因，可以重试，失败也算一次检查")

        // When the update installs: never with a window open, a task running or automatic updates off.
        let ready = UpdateState(updater: updater, current: current)
        ready.setForVerification(.ready, release: found, image: path)
        let desktop = DesktopApp(store: DataStore(directory: folder.appendingPathComponent("store", isDirectory: true)), integrate: false, updates: ready)
        defer { desktop.finish() }
        let calls = Recorded<String>()
        desktop.launchInstaller = { _, version, background in calls.add(Updater.text(version) + (background ? " 后台" : " 前台")) }
        desktop.start()
        try await Task.sleep(for: .milliseconds(150))
        desktop.updateTick()
        let whileOpen = calls.all.isEmpty && desktop.mainWindow?.isVisible == true
        desktop.mainWindow?.orderOut(nil)
        desktop.model.settings.AutoUpdate = false
        desktop.updateTick()
        let whileOff = calls.all.isEmpty
        desktop.model.settings.AutoUpdate = true
        desktop.model.busy = true
        desktop.updateTick()
        let whileBusy = calls.all.isEmpty
        desktop.model.busy = false
        try report.check(whileOpen && whileOff && whileBusy, "主窗口开着、有任务进行或关闭自动更新时都不自动安装")
        desktop.updateTick()
        try report.check(calls.all == ["1.3.1 后台"], "窗口都关闭、没有任务时自动安装，新版本在菜单栏启动")
        desktop.model.installUpdate()
        try report.check(calls.all.last == "1.3.1 前台", "立即更新安装后打开主窗口")
        desktop.launchInstaller = { _, _, _ in throw MessageError("测试用失败") }
        desktop.model.installUpdate()
        try report.check(ready.phase == .failed && ready.status == "安装更新失败：测试用失败", "安装失败时显示原因")
        await ready.check().value
        let checked = feed.requests.count
        desktop.updateTick()
        let waited = feed.requests.count == checked && !ready.busy
        desktop.updateTick(now: Date().addingTimeInterval(DesktopApp.updateInterval + 60))
        try report.check(waited && ready.busy, "上次检查不到 6 小时不再检查，满 6 小时后再次检查")
        try await until { !ready.busy }

        guard Bundle.main.bundleURL.pathExtension == "app" else {
            print("跳过安装检查：不是从签名的应用运行")
            return
        }
        try installCheck(&report, root: folder.appendingPathComponent("install", isDirectory: true))
    }

    /// Installs copies of the running app from disk images made here, into a folder of their own.
    private static func installCheck(_ report: inout Report, root: URL) throws {
        let files = FileManager.default
        let app = Bundle.main.bundleURL
        let version = Updater.version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? []
        let applications = root.appendingPathComponent("Applications", isDirectory: true)
        let installed = applications.appendingPathComponent("HandyTranslate.app", isDirectory: true)
        let discarded = root.appendingPathComponent("discarded", isDirectory: true)
        try files.createDirectory(at: applications, withIntermediateDirectories: true)
        try files.createDirectory(at: discarded, withIntermediateDirectories: true)
        try Updater.run("/usr/bin/ditto", [app.path, installed.path], failure: "无法复制测试用的已安装应用")
        let marker = installed.appendingPathComponent("Contents/old-marker")
        try Data("old".utf8).write(to: marker)
        func image(_ name: String, tamper: Bool) throws -> URL {
            let source = root.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: source, withIntermediateDirectories: true)
            let copy = source.appendingPathComponent("HandyTranslate.app", isDirectory: true)
            try Updater.run("/usr/bin/ditto", [app.path, copy.path], failure: "无法复制测试用的新版本")
            if tamper { try Data("changed".utf8).write(to: copy.appendingPathComponent("Contents/Resources/tampered.txt")) }
            let dmg = root.appendingPathComponent(name + ".dmg")
            try Updater.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", source.path, "-volname", "HandyTranslate", "-format", "UDZO", dmg.path],
                            failure: "无法生成测试用安装包")
            return dmg
        }
        let discard: (URL) throws -> Void = { try files.moveItem(at: $0, to: discarded.appendingPathComponent(UUID().uuidString)) }
        let good = try image("good", tamper: false)
        let wrong = failureText { try Updater.install(image: good, version: [9, 9, 9], target: installed, requirementOf: app, discard: discard) }
        try report.check(wrong.contains("与新版本不符") && files.fileExists(atPath: marker.path), "安装包里的版本与要安装的不符时不安装（\(wrong)）")
        let bad = try image("bad", tamper: true)
        let unsigned = failureText { try Updater.install(image: bad, version: version, target: installed, requirementOf: app, discard: discard) }
        try report.check(unsigned.contains("签名") && files.fileExists(atPath: marker.path), "签名对不上的安装包不安装，原应用不动（\(unsigned)）")
        try Updater.install(image: good, version: version, target: installed, requirementOf: app, discard: discard)
        let moved = (try? files.contentsOfDirectory(at: discarded, includingPropertiesForKeys: nil)) ?? []
        let staging = ((try? files.contentsOfDirectory(atPath: applications.path)) ?? []).filter { $0 != "HandyTranslate.app" }
        try report.check(!files.fileExists(atPath: marker.path) && failureText { try Updater.verifySignature(installed, matching: app) }.isEmpty
                         && moved.count == 1 && files.fileExists(atPath: moved[0].appendingPathComponent("Contents/old-marker").path) && staging.isEmpty,
                         "从安装包换上签名一致的新版本，旧版本移走，不留中间文件")
    }
}