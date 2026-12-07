import AppKit
import CryptoKit
import Foundation
import Security

/// A release newer than the running version, with its Mac disk image.
struct AppRelease: Sendable, Equatable {
    let version: [Int]
    let image: URL
    let sha256: String
    let size: Int
    let page: URL
    var name: String { Updater.text(version) }
}

/// Reads the latest GitHub release (drafts and pre-releases are never offered there), downloads its disk image and
/// checks it against the SHA-256 GitHub publishes for the asset. Installing also requires the new app to carry the
/// same code signature as the running one, then swaps the bundle in place and starts it again.
final class Updater: Sendable {
    static let latestRelease = URL(string: "https://api.github.com/repos/Liu-Bot24/handy-translate/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/Liu-Bot24/handy-translate/releases")!
    /// Links on the About page.
    static let links: [(String, URL)] = [
        ("GitHub", URL(string: "https://github.com/Liu-Bot24/handy-translate")!),
        ("X", URL(string: "https://x.com/liu_9982")!),
        ("知乎", URL(string: "https://www.zhihu.com/people/liuqi9982")!),
        ("更多工具", URL(string: "https://blog.liu-qi.cn/tools/")!)
    ]
    static let current: [Int] = version(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? [0, 0, 0]
    private static let maxImage = 300 * 1024 * 1024

    let feed: URL
    let folder: URL
    private let session: URLSession

    init(feed: URL = Updater.latestRelease, folder: URL? = nil) {
        self.feed = feed
        self.folder = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("HandyTranslate-Update", isDirectory: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "HandyTranslate/" + Updater.text(Updater.current)]
        session = URLSession(configuration: configuration)
    }

    /// "v1.3.0", "1.3.0+abc" and "1.3" all read as [1, 3, 0].
    static func version(_ text: String?) -> [Int]? {
        guard var core = text?.trimmingCharacters(in: .whitespaces), !core.isEmpty else { return nil }
        if core.hasPrefix("v") || core.hasPrefix("V") { core.removeFirst() }
        core = String(core.prefix { $0 != "+" && $0 != "-" })
        let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...4).contains(parts.count), parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        let numbers = parts.compactMap { $0 }
        return Array((numbers + [0, 0]).prefix(3))
    }
    static func text(_ version: [Int]) -> String { version.map(String.init).joined(separator: ".") }
    static func newer(_ a: [Int], than b: [Int]) -> Bool { a.lexicographicallyPrecedes(b) == false && a != b }

    /// The latest release when it is newer than `current`, otherwise nil.
    func check(current: [Int] = Updater.current) async throws -> AppRelease? {
        var request = URLRequest(url: feed, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .timedOut { throw MessageError("连接 GitHub 超时") }
        catch { throw MessageError("无法连接 GitHub，请检查网络") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw MessageError("GitHub 上还没有正式版本") }
        if status == 403 || status == 429 { throw MessageError("GitHub 暂时限制了查询次数，请稍后再试") }
        guard (200..<300).contains(status) else { throw MessageError("GitHub 返回 HTTP \(status)") }
        guard data.count <= 2 * 1024 * 1024 else { throw MessageError("GitHub 的回应过大") }
        return try Updater.parse(data, current: current)
    }

    static func parse(_ data: Data, current: [Int]) throws -> AppRelease? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MessageError("无法读取 GitHub 的版本信息") }
        if root["draft"] as? Bool == true || root["prerelease"] as? Bool == true { return nil }
        guard let version = version(root["tag_name"] as? String) else { throw MessageError("无法识别最新版本号") }
        guard newer(version, than: current) else { return nil }
        let name = "HandyTranslate-\(text(version)).dmg"
        guard let asset = (root["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == name }) else {
            throw MessageError("新版本 \(text(version)) 还没有 Mac 安装包")
        }
        let digest = asset["digest"] as? String ?? ""
        let hex = digest.dropFirst(7)
        guard digest.lowercased().hasPrefix("sha256:"), hex.count == 64, hex.allSatisfy(\.isHexDigit) else {
            throw MessageError("新版本的安装包没有校验值，未下载")
        }
        guard let size = asset["size"] as? Int, size > 0, size <= maxImage else { throw MessageError("新版本的安装包大小异常，未下载") }
        guard let link = asset["browser_download_url"] as? String, let image = URL(string: link),
              image.scheme == "https" || image.host == "127.0.0.1" else { throw MessageError("新版本的下载地址无效") }
        let page = (root["html_url"] as? String).flatMap(URL.init(string:)) ?? releasesPage
        return AppRelease(version: version, image: image, sha256: hex.lowercased(), size: size, page: page)
    }

    /// Downloads the disk image, or reuses one already downloaded; it is kept only when size and SHA-256 match.
    func download(_ release: AppRelease, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("HandyTranslate-\(release.name).dmg")
        if let data = try? Data(contentsOf: path), data.count == release.size, Updater.sha256(data) == release.sha256 { return path }
        let partial = path.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: partial) }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await session.bytes(for: URLRequest(url: release.image, timeoutInterval: 60)) }
        catch is CancellationError { throw CancellationError() }
        catch { throw MessageError("下载中断，请检查网络") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw MessageError("下载失败（HTTP \(status)）") }
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let file = try FileHandle(forWritingTo: partial)
        defer { try? file.close() }
        var hash = SHA256()
        var buffer = Data(capacity: 65536)
        var total = 0, reported = -1
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == 65536 {
                    total += buffer.count
                    guard total <= release.size else { throw MessageError("下载的安装包大小不符，已丢弃") }
                    hash.update(data: buffer); try file.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true)
                    let percent = total * 100 / release.size
                    if percent != reported { reported = percent; progress(Double(total) / Double(release.size)) }
                }
            }
        } catch let error as MessageError { throw error }
          catch is CancellationError { throw CancellationError() }
          catch { throw MessageError("下载中断，请检查网络") }
        total += buffer.count
        guard total <= release.size else { throw MessageError("下载的安装包大小不符，已丢弃") }
        hash.update(data: buffer); try file.write(contentsOf: buffer)
        guard total == release.size else { throw MessageError("下载不完整，请稍后再试") }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == release.sha256 else { throw MessageError("下载的安装包校验失败，已丢弃") }
        try file.close()
        _ = try? FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: partial, to: path)
        progress(1)
        return path
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Deletes downloaded images for the running version or older.
    func removeOld(current: [Int] = Updater.current) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent.hasPrefix("HandyTranslate-") {
            let name = file.lastPathComponent.dropFirst("HandyTranslate-".count).replacingOccurrences(of: ".dmg.part", with: "").replacingOccurrences(of: ".dmg", with: "")
            if let version = Updater.version(name), Updater.newer(version, than: current) { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Replaces the app at `target` with the one in the disk image. The new app must be the release's version and
    /// pass the running app's designated requirement (same identifier and signing certificate), so permissions such
    /// as Accessibility carry over. The old bundle goes through `discard` (the Trash by default).
    static func install(image: URL, version: [Int], target: URL = Bundle.main.bundleURL,
                        requirementOf signer: URL = Bundle.main.bundleURL,
                        discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else { throw MessageError("无法写入 \(parent.path)，请从 GitHub 下载安装") }
        let work = parent.appendingPathComponent(".HandyTranslate-update-" + UUID().uuidString, isDirectory: true)
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("HandyTranslate-mount-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: work)
            try? FileManager.default.removeItem(at: mount)
        }
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path], failure: "无法打开下载的安装包")
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], failure: "") }
        let source = mount.appendingPathComponent("HandyTranslate.app", isDirectory: true)
        guard let bundle = Bundle(url: source), Updater.version(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == version,
              bundle.bundleIdentifier == Bundle(url: signer)?.bundleIdentifier ?? Bundle.main.bundleIdentifier else {
            throw MessageError("安装包里的应用与新版本不符，未安装")
        }
        try verifySignature(source, matching: signer)
        let staged = work.appendingPathComponent("HandyTranslate.app", isDirectory: true)
        try run("/usr/bin/ditto", [source.path, staged.path], failure: "无法复制新版本")
        try verifySignature(staged, matching: signer)
        let old = work.appendingPathComponent("old.app", isDirectory: true)
        try FileManager.default.moveItem(at: target, to: old)
        do { try FileManager.default.moveItem(at: staged, to: target) }
        catch { try? FileManager.default.moveItem(at: old, to: target); throw MessageError("无法替换应用：" + error.localizedDescription) }
        try? discard(old)
    }

    /// The new app's signature is valid and meets the designated requirement of the app at `signer`.
    static func verifySignature(_ app: URL, matching signer: URL) throws {
        var signerCode: SecStaticCode?, code: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(signer as CFURL, [], &signerCode) == errSecSuccess, let signerCode,
              SecCodeCopyDesignatedRequirement(signerCode, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw MessageError("无法检查新版本的签名，未安装")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw MessageError("新版本的签名与当前应用不符，未安装") }
    }

    /// Starts the app at `target` once this process has exited; background keeps it in the menu bar.
    static func relaunch(_ target: URL = Bundle.main.bundleURL, background: Bool) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -n \"$2\" --args --updated $3",
                             "relaunch", String(ProcessInfo.processInfo.processIdentifier), target.path, background ? "--background" : ""]
        try process.run()
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], failure: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw MessageError(failure) }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Update state shared by the scheduled checks and the About page.
@MainActor
final class UpdateState: ObservableObject {
    enum Phase: Equatable { case idle, checking, upToDate, downloading, ready, failed }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var progress = 0.0
    private(set) var release: AppRelease?
    private(set) var image: URL?
    private(set) var error = ""
    private(set) var lastChecked: Date?
    let updater: Updater
    let current: [Int]
    private var running: Task<Void, Never>?

    init(updater: Updater = Updater(), current: [Int] = Updater.current) {
        self.updater = updater
        self.current = current
    }

    var busy: Bool { phase == .checking || phase == .downloading }
    var status: String {
        switch phase {
        case .idle: return ""
        case .checking: return "正在检查更新…"
        case .upToDate: return "已是最新版本（\(lastChecked.map { Self.clock.string(from: $0) } ?? "") 检查）"
        case .downloading: return "正在下载 \(release?.name ?? "")… \(Int(progress * 100))%"
        case .ready: return "新版本 \(release?.name ?? "") 已下载"
        case .failed: return error
        }
    }
    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    /// Checks GitHub and downloads a newer image. A check already running is joined, not repeated.
    @discardableResult
    func check() -> Task<Void, Never> {
        if let running, busy { return running }
        guard phase != .ready else { return Task {} }
        phase = .checking
        let task = Task { await run() }
        running = task
        return task
    }

    private func run() async {
        do {
            let found = try await updater.check(current: current)
            lastChecked = Date()
            guard let found else { phase = .upToDate; return }
            release = found
            progress = 0
            phase = .downloading
            image = try await updater.download(found) { value in Task { @MainActor [weak self] in self?.progress = value } }
            phase = .ready
        } catch {
            lastChecked = Date() // a failed check waits the full interval too
            self.error = "检查更新失败：" + error.localizedDescription
            phase = .failed
        }
    }

    /// The downloaded update could not be installed; the next check offers it again.
    func installFailed(_ message: String) {
        error = "安装更新失败：" + message
        phase = .failed
    }

    /// A fixed state for UI renders and checks.
    func setForVerification(_ phase: Phase, release: AppRelease? = nil, image: URL? = nil) {
        self.release = release
        self.image = image
        lastChecked = ISO8601DateFormatter().date(from: "2026-12-07T19:30:00+08:00")
        self.phase = phase
    }
}
