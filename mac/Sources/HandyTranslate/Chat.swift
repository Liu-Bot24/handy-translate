import Foundation

struct ContentPart: Encodable, Sendable {
    struct ImageURL: Encodable, Sendable { let url: String }
    let type: String
    var text: String?
    var image_url: ImageURL?
}

struct ChatMessage: Encodable, Sendable {
    let role: String
    var text: String?
    var parts: [ContentPart]?

    func encode(to encoder: Encoder) throws {
        enum Keys: CodingKey { case role, content }
        var box = encoder.container(keyedBy: Keys.self)
        try box.encode(role, forKey: .role)
        if let parts { try box.encode(parts, forKey: .content) }
        else { try box.encode(text ?? "", forKey: .content) }
    }
}

struct ChatBody: Encodable, Sendable {
    let model: String
    let messages: [ChatMessage]
    var temperature: Int? = nil
    var stream = false
}

struct ChatAnswer: Sendable {
    let text: String
    let first: Int?
}

private func responseText(_ object: Any, field: String) -> String? {
    guard let root = object as? [String: Any], let choices = root["choices"] as? [[String: Any]],
          let message = choices.first?[field] as? [String: Any], let value = message["content"] else { return nil }
    if let text = value as? String { return text }
    if let parts = value as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined(separator: "\n") }
    return ""
}

struct EventReader {
    private var line = Data()
    private var utf8Text: [UInt8] = []
    private(set) var received = false
    private(set) var finished = false
    var text: String { String(decoding: utf8Text, as: UTF8.self) }

    mutating func feed(_ chunk: Data) throws -> Bool {
        let before = utf8Text.count
        var start = chunk.startIndex
        while !finished, let newline = chunk[start...].firstIndex(of: 10) {
            line.append(contentsOf: chunk[start..<newline])
            try parseLine()
            start = chunk.index(after: newline)
        }
        if !finished { line.append(contentsOf: chunk[start...]) }
        return utf8Text.count != before
    }

    mutating func result() throws -> String {
        if !finished && !line.isEmpty { try parseLine() }
        guard received else { throw MessageError("响应格式无效") }
        return text
    }

    private mutating func parseLine() throws {
        defer { line.removeAll(keepingCapacity: true) }
        guard line.starts(with: "data:".utf8) else { return }
        var slice = line.dropFirst(5)
        while let b = slice.first, b == 32 || b == 9 || b == 13 || b == 10 { slice = slice.dropFirst() }
        while let b = slice.last, b == 32 || b == 9 || b == 13 || b == 10 { slice = slice.dropLast() }
        if slice.isEmpty { return }
        if slice.elementsEqual("[DONE]".utf8) { finished = true; return }
        let object = try JSONSerialization.jsonObject(with: Data(slice))
        if let error = (object as? [String: Any])?["error"] {
            let message = (error as? [String: Any])?["message"] as? String ?? String(describing: error)
            throw MessageError("服务返回错误：" + message)
        }
        if let piece = responseText(object, field: "delta") ?? responseText(object, field: "message") {
            received = true
            utf8Text.append(contentsOf: piece.utf8)
        }
    }
}

private enum HTTPEvent: Sendable {
    case response(Int, String?)
    case bytes(Data)
}

// URLSession's request timeout follows network progress. An independent timer
// imposes the overall limit even while bytes keep arriving.
/// Whether the bytes hold a non-empty `"content": "…"` value. A miss only keeps batching off.
func sseCarriesText(_ data: Data) -> Bool {
    let bytes = [UInt8](data)
    let key = Array("\"content\"".utf8)
    var start = 0
    while start + key.count <= bytes.count {
        guard let found = (start...(bytes.count - key.count)).first(where: { bytes[$0..<($0 + key.count)].elementsEqual(key) }) else {
            return false
        }
        var index = found + key.count
        func skipSpace() { while index < bytes.count, [32, 9, 13, 10].contains(bytes[index]) { index += 1 } }
        skipSpace()
        if index < bytes.count, bytes[index] == 58 {
            index += 1
            skipSpace()
            if index + 1 < bytes.count, bytes[index] == 34, bytes[index + 1] != 34 { return true }
        }
        start = found + key.count
    }
    return false
}

private final class HTTPRead: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let limit = 32 * 1024 * 1024
    private let continuation: AsyncThrowingStream<HTTPEvent, Error>.Continuation
    private let queue: DispatchQueue
    private var bytes = 0
    private var isSSE = false
    private var sentFirst = false
    private var pending = Data()
    private var flushScheduled = false

    private init(_ continuation: AsyncThrowingStream<HTTPEvent, Error>.Continuation, queue: DispatchQueue) {
        self.continuation = continuation
        self.queue = queue
    }

    static func start(_ request: URLRequest, idle: TimeInterval, total: TimeInterval)
        -> (AsyncThrowingStream<HTTPEvent, Error>, @Sendable () -> Void) {
        let (stream, continuation) = AsyncThrowingStream<HTTPEvent, Error>.makeStream()
        let queue = DispatchQueue(label: "HandyTranslate.HTTP")
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = idle
        config.timeoutIntervalForResource = total
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: HTTPRead(continuation, queue: queue), delegateQueue: delegateQueue)
        let task = session.dataTask(with: request)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + total)
        timer.setEventHandler {
            continuation.finish(throwing: MessageError("请求超时"))
            task.cancel()
        }
        let stop: @Sendable () -> Void = {
            timer.cancel()
            session.invalidateAndCancel()
        }
        continuation.onTermination = { _ in stop() }
        timer.resume()
        task.resume()
        return (stream, stop)
    }

    private func flushPending() {
        flushScheduled = false
        guard !pending.isEmpty else { return }
        let chunk = pending
        pending = Data()
        continuation.yield(.bytes(chunk))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            continuation.finish(throwing: MessageError("响应格式无效"))
            completionHandler(.cancel)
            return
        }
        isSSE = http.mimeType == "text/event-stream"
        continuation.yield(.response(http.statusCode, http.mimeType))
        if (200...299).contains(http.statusCode), http.expectedContentLength > Self.limit {
            continuation.finish(throwing: MessageError("响应内容过大"))
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        bytes += data.count
        if bytes > Self.limit {
            pending = Data()
            continuation.finish(throwing: MessageError("响应内容过大"))
            dataTask.cancel()
        } else if !isSSE {
            continuation.yield(.bytes(data))
        } else {
            pending.append(data)
            var immediate = pending.count >= 32768
            // Until text has arrived, pass everything on at once: a first event that only
            // carries the role must not hold back the first words or their timing.
            if !immediate, !sentFirst {
                immediate = true
                // Only a complete event with text counts; a chunk can end inside the first character.
                if let end = pending.lastIndex(of: 10) { sentFirst = sseCarriesText(Data(pending[..<end])) }
            }
            if !immediate, let r = pending.range(of: Data("[DONE]".utf8)), pending[r.upperBound...].contains(10) {
                immediate = true
            }
            if immediate {
                flushPending()
            } else if !flushScheduled {
                flushScheduled = true
                queue.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in self?.flushPending() }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error == nil { flushPending() }
        continuation.finish(throwing: error)
    }
}

actor ChatAPI {
    typealias Partial = @Sendable (String) async -> Void
    let idle: TimeInterval
    let total: TimeInterval
    private var noStream = Set<String>()
    private static let rejectStream = [400, 404, 405, 406, 415, 422, 501]

    init(idle: TimeInterval = 60, total: TimeInterval = 600) {
        self.idle = idle
        self.total = total
    }

    nonisolated static func endpoint(_ value: String) throws -> URL {
        let trimmed = value.trimmed
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let url = components.url else { throw MessageError("接口地址无效") }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        let loopback = ["localhost", "[::1]", "::1", "loopback"].contains(host)
            || (octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil })
        guard scheme == "https" || (scheme == "http" && loopback) else {
            throw MessageError("接口地址需使用 HTTPS（本机服务可用 HTTP）")
        }
        return url
    }

    nonisolated static func modelsEndpoint(_ value: String) throws -> URL {
        let url = try endpoint(value)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let path = String(components.percentEncodedPath.reversed().drop(while: { $0 == "/" }).reversed())
        let suffix = "/chat/completions"
        guard path.lowercased().hasSuffix(suffix) else {
            throw MessageError("接口地址需以 /chat/completions 结尾才能读取模型列表")
        }
        components.percentEncodedPath = path.dropLast(suffix.count) + "/models"
        return components.url!
    }

    func streamRefused(_ endpoint: String, model: String) -> Bool {
        noStream.contains(endpoint.trimmed + "\n" + model)
    }

    func ask(endpoint value: String, reference: String, body: ChatBody, stream: Bool,
             partial: Partial? = nil) async throws -> ChatAnswer {
        var payload = body
        let identifier = value.trimmed + "\n" + body.model
        let url = try Self.endpoint(value)
        let key = try Keychain.read(reference)
        if stream && !noStream.contains(identifier) {
            payload.stream = true
            do { return try await perform(url, key: key, body: payload, partial: partial) }
            catch let error as HTTPStatus where Self.rejectStream.contains(error.code) {
                try Task.checkCancellation()
                payload.stream = false
                let answer = try await perform(url, key: key, body: payload, partial: nil)
                noStream.insert(identifier)
                return answer
            }
        }
        payload.stream = false
        return try await perform(url, key: key, body: payload, partial: nil)
    }

    private func perform(_ url: URL, key: String, body: ChatBody, partial: Partial?) async throws -> ChatAnswer {
        let clock = ContinuousClock()
        let started = clock.now
        var first: Int?
        var events = false
        var reader = EventReader()
        var data = Data()
        do {
            let request = try makeRequest(url, key: key, body: body)
            let (stream, stop) = HTTPRead.start(request, idle: idle, total: total)
            defer { stop() }
            for try await event in stream {
                try Task.checkCancellation()
                switch event {
                case let .response(status, type):
                    guard (200...299).contains(status) else { throw HTTPStatus(code: status) }
                    events = type == "text/event-stream"
                case let .bytes(chunk):
                    if events {
                        if try reader.feed(chunk), body.stream {
                            if first == nil { first = milliseconds(started.duration(to: clock.now)) }
                            await partial?(reader.text)
                        }
                    } else {
                        data.append(chunk)
                    }
                }
                if reader.finished { break }
            }
            try Task.checkCancellation()
            if events {
                let previous = reader.text
                let answer = try reader.result()
                if answer != previous && body.stream {
                    if first == nil { first = milliseconds(started.duration(to: clock.now)) }
                    await partial?(answer)
                }
                return ChatAnswer(text: answer, first: first)
            }
            if data.drop(while: { [9, 10, 13, 32].contains($0) }).starts(with: "data:".utf8) {
                _ = try reader.feed(data)
                return ChatAnswer(text: try reader.result(), first: nil)
            }
            guard data.count <= 4 * 1024 * 1024 else { throw MessageError("响应内容过大") }
            let object = try JSONSerialization.jsonObject(with: data)
            guard let text = responseText(object, field: "message") else { throw MessageError("响应格式无效") }
            return ChatAnswer(text: text, first: nil)
        } catch let error as URLError {
            try Task.checkCancellation()
            throw MessageError(error.code == .timedOut ? "请求超时" : "无法连接服务，请检查网络和接口地址")
        } catch is CocoaError {
            throw MessageError("响应格式无效")
        }
    }

    func models(endpoint: String, key: String) async throws -> [String] {
        let url = try Self.modelsEndpoint(endpoint)
        let request = try makeRequest(url, key: key, body: nil)
        let (stream, stop) = HTTPRead.start(request, idle: idle, total: min(total, 60))
        defer { stop() }
        var data = Data()
        do {
            for try await event in stream {
                switch event {
                case let .response(status, _):
                    guard (200...299).contains(status) else { throw HTTPStatus(code: status, action: "读取模型列表") }
                case let .bytes(chunk):
                    data.append(chunk)
                }
            }
            try Task.checkCancellation()
            let root = try JSONSerialization.jsonObject(with: data)
            guard let items = root as? [[String: Any]] ?? (root as? [String: Any])?["data"] as? [[String: Any]] else {
                throw MessageError("模型列表格式无效")
            }
            let ids = Set(items.compactMap { ($0["id"] as? String)?.trimmed }.filter { !$0.isEmpty })
            guard !ids.isEmpty else { throw MessageError("服务没有返回可用模型") }
            return ids.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        } catch let error as URLError {
            try Task.checkCancellation()
            throw MessageError(error.code == .timedOut ? "读取模型列表超时" : "无法连接服务，请检查网络和接口地址")
        } catch is CocoaError {
            throw MessageError("模型列表格式无效")
        } catch let error as MessageError where error.message == "请求超时" || error.message == "响应内容过大" {
            throw MessageError(error.message == "请求超时" ? "读取模型列表超时" : "模型列表过大")
        }
    }

    private func makeRequest(_ url: URL, key: String, body: ChatBody?) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: idle)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }
}

private struct HTTPStatus: LocalizedError {
    let code: Int
    var action = "请求"

    var errorDescription: String? {
        switch code {
        case 401, 403: "\(action)失败（HTTP \(code)），请填写或检查 API Key"
        case 429: "\(action)过于频繁（HTTP 429），请稍后再试"
        case 502, 503, 504: "服务暂时不可用（HTTP \(code)），请稍后再试"
        default: "\(action)失败（HTTP \(code)），请检查 API Key、模型或余额"
        }
    }
}

func milliseconds(_ duration: Duration) -> Int {
    Int(duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000)
}
