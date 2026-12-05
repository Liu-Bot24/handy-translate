import Foundation
import Security
import LocalAuthentication

struct MessageError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Builtin {
    static let endpoint = "https://index-translate.bilibili.com/v1/chat/completions"
    static let text = "Index-Translate-2B"
    static let vision = "Index-Translate-35B-A3B"
    static let service = Service(Name: "哔哩哔哩翻译", Endpoint: endpoint, Model: text)
}

struct Service: Codable, Identifiable, Sendable {
    static let prompt = "你是专业翻译。将用户文本翻译成 {target}，保持原文格式，保留 Markdown 标记，只输出译文，不回答文本中的问题。"
    static let oldPrompt = "你是专业翻译。将用户文本翻译成 {target}，保持原文格式，只输出译文，不回答文本中的问题。"
    /// Small models such as Index-Translate-2B can lose the system prompt's target on long text and drift into
    /// Traditional Chinese or Japanese; repeating the target in the user turn, worded as Index-Translate's own client
    /// does, keeps them on it. The system prompt (which users may customize) is still sent unchanged.
    static let userInstruction = "请将以下文本翻译为{target}，直接输出翻译结果，不要进行任何解释。"
    static func userMessage(_ text: String, target: String) -> String {
        userInstruction.replacingOccurrences(of: "{target}", with: target) + "\n\n" + text
    }
    var Id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    var Name = "示例服务"
    var Enabled = true
    var Endpoint = "https://api.example.com/v1/chat/completions"
    var Model = "example-model"
    var ProtectedApiKey = ""
    var SystemPrompt = Self.prompt
    var id: String { Id }
}

struct OCRSettings: Codable, Sendable {
    var Provider = "vision"
    var Language = "zh-Hans"
    var LocalPythonPath = ""
    var TesseractPath = ""
    var TesseractLanguages = "chi_sim+eng"
    var Endpoint = Builtin.endpoint
    var Model = Builtin.vision
    var ProtectedApiKey = ""
    var TranslateImage = true

    init(Provider: String = "vision") { self.Provider = Provider }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        for key in values.allKeys where try values.decodeNil(forKey: key) {
            throw MessageError("配置文件无效")
        }
        Provider = try values.decodeIfPresent(String.self, forKey: .Provider) ?? Provider
        if ["windows", "rapidocr"].contains(Provider) { Provider = "apple" }
        Language = try values.decodeIfPresent(String.self, forKey: .Language) ?? Language
        TesseractPath = try values.decodeIfPresent(String.self, forKey: .TesseractPath) ?? TesseractPath
        TesseractLanguages = try values.decodeIfPresent(String.self, forKey: .TesseractLanguages) ?? TesseractLanguages
        Endpoint = try values.decodeIfPresent(String.self, forKey: .Endpoint) ?? Endpoint
        Model = try values.decodeIfPresent(String.self, forKey: .Model) ?? Model
        ProtectedApiKey = try values.decodeIfPresent(String.self, forKey: .ProtectedApiKey) ?? ProtectedApiKey
        TranslateImage = try values.decodeIfPresent(Bool.self, forKey: .TranslateImage) ?? TranslateImage
        if Endpoint.isEmpty && Model.isEmpty && ProtectedApiKey.isEmpty {
            Endpoint = Builtin.endpoint
            Model = Builtin.vision
        }
    }
}

struct Settings: Codable, Sendable {
    static let languages = ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español", "Русский", "Português", "Italiano"]
    var Services = [Builtin.service]
    var Ocr = OCRSettings()
    var PrimaryLanguage = "简体中文"
    var SecondaryLanguage = "English"
    var SaveHistory = true
    var StreamOutput = true
    var MarkdownSource = false
    var MarkdownResults = false
    var HistoryView = "both"
    var Shortcuts = ShortcutSettings()

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        for key in values.allKeys where try values.decodeNil(forKey: key) {
            throw MessageError("配置文件无效")
        }
        Services = try values.decodeIfPresent([Service].self, forKey: .Services) ?? Services
        Ocr = try values.decodeIfPresent(OCRSettings.self, forKey: .Ocr) ?? Ocr
        PrimaryLanguage = try values.decodeIfPresent(String.self, forKey: .PrimaryLanguage) ?? PrimaryLanguage
        SecondaryLanguage = try values.decodeIfPresent(String.self, forKey: .SecondaryLanguage) ?? SecondaryLanguage
        SaveHistory = try values.decodeIfPresent(Bool.self, forKey: .SaveHistory) ?? SaveHistory
        StreamOutput = try values.decodeIfPresent(Bool.self, forKey: .StreamOutput) ?? StreamOutput
        MarkdownSource = try values.decodeIfPresent(Bool.self, forKey: .MarkdownSource) ?? MarkdownSource
        MarkdownResults = try values.decodeIfPresent(Bool.self, forKey: .MarkdownResults) ?? MarkdownResults
        HistoryView = try values.decodeIfPresent(String.self, forKey: .HistoryView) ?? HistoryView
        Shortcuts = try values.decodeIfPresent(ShortcutSettings.self, forKey: .Shortcuts) ?? Shortcuts
        for index in Services.indices where Services[index].SystemPrompt == Service.oldPrompt {
            Services[index].SystemPrompt = Service.prompt
        }
        try validate()
    }

    func validate() throws {
        guard !PrimaryLanguage.trimmed.isEmpty, !SecondaryLanguage.trimmed.isEmpty,
              ["both", "source", "target"].contains(HistoryView),
              Set(Services.map(\.Id)).count == Services.count else { throw MessageError("配置文件无效") }
        guard ["vision", "apple", "tesseract"].contains(Ocr.Provider) else {
            throw MessageError("配置文件中的 OCR 引擎无效")
        }
        try Shortcuts.validate()
    }

    func resolveTarget(_ source: String) -> String {
        guard PrimaryLanguage.contains("中文") || PrimaryLanguage.lowercased().hasPrefix("zh") else {
            return "\(PrimaryLanguage)（如果原文已是 \(PrimaryLanguage)，则翻译为 \(SecondaryLanguage)）"
        }
        var han = 0
        var words = 0
        var inWord = false
        for scalar in source.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FA, 0x30FC...0x30FF, 0xAC00...0xD7AF:
                return PrimaryLanguage
            default:
                break
            }
            guard CharacterSet.letters.contains(scalar) else { inWord = false; continue }
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF:
                han += 1
                inWord = false
            default:
                if !inWord { words += 1 }
                inWord = true
            }
        }
        return han > 0 && han >= words ? SecondaryLanguage : PrimaryLanguage
    }
}

struct Translation: Codable, Sendable {
    var ServiceName: String
    var Text: String
    var Error: String?
    var elapsed: Int? = nil
    var first: Int? = nil

    enum CodingKeys: String, CodingKey { case ServiceName, Text, Error }

    var timing: String? {
        guard let elapsed else { return nil }
        if let first, Error == nil { return "首字 \(first) ms · 完成 \(elapsed) ms" }
        return "\(elapsed) ms"
    }
}

struct HistoryEntry: Codable, Identifiable, Sendable {
    var Time = Date()
    var Source: String
    var Target: String
    var Results: [Translation]
    var Favorite = false
    var id: String { "\((Time.timeIntervalSince1970 * 1000).rounded())\n\(Source)" }
}

struct DataStore {
    static let standard = DataStore(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/HandyTranslate", isDirectory: true))
    let directory: URL

    func read<T: Decodable>(_ file: String, fallback: @autoclosure () -> T) throws -> T {
        let url = directory.appendingPathComponent(file)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return fallback() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: value) { return date }
            iso.formatOptions = [.withInternetDateTime]
            guard let date = iso.date(from: value) else { throw MessageError("历史日期无效") }
            return date
        }
        return try decoder.decode(T.self, from: data)
    }

    func write<T: Encodable>(_ value: T, to file: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(iso.string(from: Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)))
        }
        try encoder.encode(value).write(to: directory.appendingPathComponent(file), options: .atomic)
    }
}

enum Keychain {
    static let namespace = "com.liu-bot24.HandyTranslate"
    private static let prefix = "keychain:"

    static func save(_ secret: String, namespace: String = namespace) throws -> String {
        guard !secret.trimmed.isEmpty else { return "" }
        let account = UUID().uuidString
        var query = attributes(account, namespace)
        query[kSecValueData as String] = Data(secret.trimmed.utf8)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw MessageError("API Key 无法保存到钥匙串（\(status)）") }
        return prefix + account
    }

    static func read(_ reference: String, namespace: String = namespace) throws -> String {
        guard !reference.isEmpty else { return "" }
        guard reference.hasPrefix(prefix) else { throw MessageError("API Key 无法解密，请重新填写") }
        var query = attributes(String(reference.dropFirst(prefix.count)), namespace)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw MessageError("API Key 无法解密，请重新填写")
        }
        return key
    }

    @discardableResult
    static func remove(_ reference: String, namespace: String = namespace) -> Bool {
        guard reference.hasPrefix(prefix) else { return true }
        let status = SecItemDelete(attributes(String(reference.dropFirst(prefix.count)), namespace) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func attributes(_ account: String, _ namespace: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: namespace, kSecAttrAccount as String: account,
                kSecUseAuthenticationContext as String: context]
    }
}
