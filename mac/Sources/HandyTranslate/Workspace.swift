import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CardStream: ObservableObject {
    @Published var paragraphs: [String] = []
    @Published var tail = ""
    @Published var empty = true
    private var parsedUTF8 = 0

    func update(_ text: String) {
        let utf8 = text.utf8
        if utf8.count < parsedUTF8 {
            paragraphs = []
            parsedUTF8 = 0
        }
        var start = utf8.index(utf8.startIndex, offsetBy: parsedUTF8)
        var added: [String] = []
        while let nl = utf8[start...].firstIndex(of: 10) {
            var end = nl
            if end > start, utf8[utf8.index(before: end)] == 13 { end = utf8.index(before: end) }
            added.append(String(decoding: utf8[start..<end], as: UTF8.self))
            start = utf8.index(after: nl)
            parsedUTF8 = utf8.distance(from: utf8.startIndex, to: start)
        }
        if !added.isEmpty { paragraphs.append(contentsOf: added) }
        let nextTail = String(decoding: utf8[start...], as: UTF8.self)
        if tail != nextTail { tail = nextTail }
        let nextEmpty = text.isEmpty
        if empty != nextEmpty { empty = nextEmpty }
    }
}

/// One request's loop guard, the text it kept and the request to stop.
@MainActor
final class LoopWatch {
    let repetition: RepetitionGuard
    let start: ContinuousClock.Instant
    var kept: String?
    var first: Int?
    var request: Task<ChatAnswer, Error>?

    init(source: String, start: ContinuousClock.Instant) {
        repetition = RepetitionGuard(source: source)
        self.start = start
    }
}

struct ResultCard: Identifiable {
    let id: String
    var result: Translation
    var service: Service? = nil
    var stream: CardStream? = nil
    var generating = false
    var cancelled = false
    var folded = false
    var dismissed = false
    var isOCR = false
}

@MainActor
final class Workspace: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var settings: Settings
    @Published var source = ""
    @Published var focusRequest = UUID()
    @Published var target = "自动"
    private var _cards: [ResultCard] = []
    var cards: [ResultCard] {
        get { _cards }
        set { objectWillChange.send(); _cards = newValue }
    }
    @Published var history: [HistoryEntry] = []
    @Published var status = ""
    @Published var busy = false
    @Published var pinned = false
    @Published var speaking: String?
    @Published var historyError = ""
    @Published var conflicts: Set<Shortcut> = []
    let store: DataStore?
    let chat: ChatAPI
    var showMain: () -> Void = {}
    var hideMain: () -> Void = {}
    var showSettings: () -> Void = {}
    var showHistory: () -> Void = {}
    var pinWindow: (Bool) -> Void = { _ in }
    /// Registers the saved global shortcuts again after they change.
    var applyShortcuts: () -> Void = {}
    /// Pauses the global shortcuts while a new one is being recorded.
    var pauseShortcuts: (Bool) -> Void = { _ in }
    /// Update checks shared by the scheduled checks and the About page.
    let updates: UpdateState
    /// Installs the downloaded update now and opens the new version.
    var installUpdate: () -> Void = {}
    private var operation: Task<Void, Never>?
    private var speech: AVSpeechSynthesizer?
    private var utterance: AVSpeechUtterance?
    private var runSource = ""
    private var runTarget = ""
    private var shownTarget = ""
    private var savedRun: String?
    private var unusedKeys = Set<String>()

    init(settings: Settings = Settings(), store: DataStore? = nil, chat: ChatAPI = ChatAPI(), updates: UpdateState? = nil) {
        self.settings = settings
        self.store = store
        self.chat = chat
        self.updates = updates ?? UpdateState()
        super.init()
    }

    func loadHistory() {
        guard let store else { return }
        do {
            history = try store.read("history.json", fallback: [])
            historyError = ""
        } catch {
            historyError = "读取历史失败：" + error.localizedDescription
        }
    }

    func setSettings(_ newValue: Settings) throws {
        var value = newValue
        value.ensureSelection()
        try value.validate()
        try store?.write(value, to: "settings.json")
        unusedKeys.formUnion(keyReferences(settings).subtracting(keyReferences(value)))
        let shortcutsChanged = value.Shortcuts != settings.Shortcuts
        settings = value
        if shortcutsChanged { applyShortcuts() }
        reapKeys()
    }

    private func keyReferences(_ settings: Settings) -> Set<String> {
        Set(settings.Services.map(\.ProtectedApiKey) + [settings.Ocr.ProtectedApiKey])
    }

    private func reapKeys() {
        guard !busy else { return }
        // Only a failed or cancelled card can ask its service again.
        let retryable = cards.filter { !$0.dismissed && ($0.cancelled || $0.result.Error != nil) }
        let inUse = keyReferences(settings).union(retryable.compactMap { $0.service?.ProtectedApiKey })
        let removable = unusedKeys.subtracting(inUse).filter { Keychain.remove($0) }
        unusedKeys.subtract(removable)
    }

    /// At quit: stop the running task, which also stops a running Tesseract.
    func cancelForQuit() { operation?.cancel() }

    /// At quit no request will use a replaced key again, so remove it even while busy.
    func releaseUnusedKeys() {
        let removable = unusedKeys.subtracting(keyReferences(settings)).filter { Keychain.remove($0) }
        unusedKeys.subtract(removable)
    }

    func changeSettings(_ change: (inout Settings) -> Void) {
        var next = settings
        change(&next)
        do { try setSettings(next) }
        catch { status = "设置保存失败：" + error.localizedDescription }
    }

    func editHistory(_ change: (inout [HistoryEntry]) throws -> Void) {
        do {
            var entries: [HistoryEntry]
            if let store { entries = try store.read("history.json", fallback: []) }
            else { entries = history }
            try change(&entries)
            try store?.write(entries, to: "history.json")
            history = entries
            historyError = ""
        } catch {
            historyError = "历史记录保存失败：" + error.localizedDescription
            status = historyError
        }
    }

    func reuse(_ text: String) {
        guard !busy else { return }
        source = text
        showMain()
    }

    func clear() {
        guard !busy else { return }
        stopSpeaking()
        source = ""
        cards = []
        status = ""
        savedRun = nil
        reapKeys()
        focusRequest = UUID()
    }

    func cancelOrHide() {
        if busy { operation?.cancel() }
        else { hideMain() }
    }

    func togglePin() {
        pinned.toggle()
        pinWindow(pinned)
    }

    func fold(_ id: String) {
        if let index = cards.firstIndex(where: { $0.id == id }) { cards[index].folded.toggle() }
    }

    func dismiss(_ id: String) {
        if let index = cards.firstIndex(where: { $0.id == id }) {
            cards[index].dismissed = true
            if !busy { setFailureStatus(); reapKeys() }
        }
    }

    func retry(_ id: String) {
        guard !busy, let card = cards.first(where: { $0.id == id }), !card.dismissed,
              let service = card.service, card.result.Error != nil || card.cancelled else { return }
        let stream = settings.StreamOutput
        status = "正在重试 \(service.Name)…"
        launch {
            self.beginCard(id, name: service.Name, service: service)
            await self.translateCard(id, text: self.runSource, language: self.runTarget, service: service, stream: stream)
            if Task.isCancelled {
                self.status = "已取消"
                return
            }
            self.setFailureStatus()
            if self.cards.first(where: { $0.id == id })?.result.Error == nil { self.saveRun(update: true) }
        }
    }

    /// Ticks or unticks a service in the model picker; false when it is the last ticked one, which stays.
    @discardableResult
    func toggleService(_ id: String) -> Bool {
        guard let index = settings.Services.firstIndex(where: { $0.Id == id }) else { return true }
        if settings.Services[index].Selected && settings.translatingServices.count == 1 { return false }
        changeSettings { $0.Services[index].Selected.toggle() }
        return true
    }

    /// Translates a result's text again with another service, in that card's place. History keeps the run's entry and
    /// gets the new answer; another service that fails, or a cancelled request, leaves the card as it was.
    func switchModel(_ id: String, to service: Service) {
        guard !busy, let old = cards.first(where: { $0.id == id }), !old.dismissed, !old.isOCR, old.service != nil else { return }
        let stream = settings.StreamOutput
        status = "正在用 \(service.Name) 重译…"
        launch {
            self.beginCard(id, name: service.Name, service: service)
            await self.translateCard(id, text: self.runSource, language: self.runTarget, service: service, stream: stream)
            guard let index = self.cards.firstIndex(where: { $0.id == id }) else { return }
            let now = self.cards[index]
            if Task.isCancelled || now.cancelled {
                self.cards[index] = old
                self.status = "已取消"
            } else if let error = now.result.Error, old.result.Error == nil, !old.cancelled {
                self.cards[index] = old
                self.status = "\(service.Name) 重译失败：\(error)"
            } else {
                self.setFailureStatus()
                if now.result.Error == nil { self.saveRun(update: true) }
            }
        }
    }

    func translate() {
        guard !busy else { return }
        let text = source.trimmed
        guard !text.isEmpty else { status = "请输入要翻译的文本"; return }
        let enabled = settings.translatingServices
        guard !enabled.isEmpty else {
            status = settings.Services.contains(where: \.Enabled) ? "没有参与翻译的模型，请在右上角勾选" : "没有已启用的翻译服务，请在设置中添加"
            return
        }
        guard enabled.count <= 12 else { status = "翻译失败：最多同时启用 12 个翻译服务"; return }
        let language = target == "自动" ? settings.resolveTarget(text) : target
        let shown = target == "自动" ? displayTarget(language) : target
        let stream = settings.StreamOutput
        stopSpeaking()
        cards = []
        savedRun = nil
        runSource = text
        runTarget = language
        shownTarget = shown
        status = "正在翻译…"
        launch {
            await withTaskGroup(of: Void.self) { group in
                var remaining = enabled.makeIterator()
                for _ in 0..<min(4, enabled.count) {
                    if let service = remaining.next() {
                        group.addTask { await self.translateNewCard(text, language, service, stream) }
                    }
                }
                while await group.next() != nil {
                    if !Task.isCancelled, let service = remaining.next() {
                        group.addTask { await self.translateNewCard(text, language, service, stream) }
                    }
                }
            }
            if Task.isCancelled { self.status = "已取消" }
            else {
                self.setFailureStatus()
                self.saveRun()
            }
        }
    }

    private func translateNewCard(_ text: String, _ language: String, _ service: Service, _ stream: Bool) async {
        guard !Task.isCancelled else { return }
        beginCard(service.id, name: service.Name, service: service)
        await translateCard(service.id, text: text, language: language, service: service, stream: stream)
    }

    private func translateCard(_ id: String, text: String, language: String, service: Service, stream: Bool) async {
        let start = ContinuousClock.now
        // An answer stuck repeating itself is stopped here, keeping the text before the repetition.
        let watch = LoopWatch(source: text, start: start)
        do {
            guard !service.Model.trimmed.isEmpty else { throw MessageError("未设置模型") }
            let body = ChatBody(model: service.Model, messages: [
                ChatMessage(role: "system", text: Service.systemPrompt), ChatMessage(role: "user", text: Service.userMessage(text, target: language))
            ])
            let chat = self.chat
            let request = Task {
                try await chat.ask(endpoint: service.Endpoint, reference: service.ProtectedApiKey, body: body, stream: stream,
                                   partial: { await self.streamed(id, $0, watch) })
            }
            watch.request = request
            var answer: ChatAnswer
            do {
                answer = try await withTaskCancellationHandler { try await request.value } onCancel: { request.cancel() }
            } catch {
                guard let kept = watch.kept, !Task.isCancelled else { throw error }
                answer = ChatAnswer(text: kept, first: watch.first)
            }
            try Task.checkCancellation()
            // A service that does not stream returns the whole loop at once.
            if watch.kept == nil, let kept = watch.repetition.final(answer.text) { watch.kept = kept }
            if let kept = watch.kept { answer = ChatAnswer(text: kept, first: answer.first ?? watch.first) }
            guard !answer.text.trimmed.isEmpty else { throw MessageError("未返回译文") }
            finishCard(id, answer: answer, start: start, warning: watch.kept == nil ? nil : RepetitionGuard.notice)
        } catch {
            failCard(id, error: error, start: start)
        }
    }

    private func streamed(_ id: String, _ text: String, _ watch: LoopWatch) {
        guard watch.kept == nil else { return }
        if watch.first == nil { watch.first = milliseconds(watch.start.duration(to: .now)) }
        if let kept = watch.repetition.check(text) {
            watch.kept = kept
            watch.request?.cancel()
            updatePartial(id, kept)
            return
        }
        updatePartial(id, text)
    }

    private func beginCard(_ id: String, name: String, service: Service? = nil) {
        let card = ResultCard(id: id, result: Translation(ServiceName: name, Text: ""),
                              service: service, stream: CardStream(), generating: true)
        if let index = cards.firstIndex(where: { $0.id == id }) { cards[index] = card }
        else { cards.append(card) }
    }

    private func updatePartial(_ id: String, _ text: String) {
        guard let index = _cards.firstIndex(where: { $0.id == id && $0.generating }) else { return }
        _cards[index].result.Text = text
        _cards[index].stream?.update(text)
    }

    private func finishCard(_ id: String, answer: ChatAnswer, start: ContinuousClock.Instant, warning: String? = nil) {
        guard let index = _cards.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        _cards[index].generating = false
        _cards[index].stream = nil
        _cards[index].result.Text = answer.text
        _cards[index].result.elapsed = milliseconds(start.duration(to: .now))
        _cards[index].result.first = answer.first
        _cards[index].result.warning = warning
    }

    private func failCard(_ id: String, error: Error, start: ContinuousClock.Instant) {
        guard let index = _cards.firstIndex(where: { $0.id == id }) else { return }
        objectWillChange.send()
        _cards[index].generating = false
        _cards[index].stream = nil
        _cards[index].result.elapsed = milliseconds(start.duration(to: .now))
        if Task.isCancelled || error is CancellationError {
            _cards[index].cancelled = true
        } else {
            _cards[index].result.Error = error.localizedDescription
        }
    }

    private func displayTarget(_ language: String) -> String {
        if language == settings.PrimaryLanguage || language == settings.SecondaryLanguage { return language }
        return "\(settings.PrimaryLanguage) / \(settings.SecondaryLanguage)"
    }

    private func setFailureStatus() {
        let failed = cards.filter { !$0.dismissed && $0.result.Error != nil }.count
        status = failed == 0 ? "" : "\(failed) 个服务失败"
    }

    private func saveRun(update: Bool = false) {
        guard settings.SaveHistory else { return }
        let results = cards.filter { !$0.cancelled && !$0.generating }.map(\.result)
        guard results.contains(where: { $0.Error == nil }) else { return }
        if update, let savedRun {
            editHistory { entries in
                if let index = entries.firstIndex(where: { $0.id == savedRun }) { entries[index].Results = results }
            }
        } else {
            let entry = HistoryEntry(Source: runSource, Target: shownTarget, Results: results)
            editHistory {
                $0.insert(entry, at: 0)
                $0 = $0.enumerated().filter { $0.offset < 300 || $0.element.Favorite }.map(\.element)
            }
            if history.first?.id == entry.id { savedRun = entry.id }
        }
    }

    private func launch(_ body: @escaping @MainActor () async -> Void,
                        then: @escaping @MainActor () -> Void = {}) {
        busy = true
        operation = Task {
            await body()
            self.busy = false
            self.operation = nil
            self.reapKeys()
            if !Task.isCancelled { then() }
        }
    }

    func clipboard(_ pasteboard: NSPasteboard = .general) {
        guard !busy else { status = "请等待当前任务完成"; return }
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            image(data, translate: true)
        } else if let text = pasteboard.string(forType: .string) {
            source = text
            if text.trimmed.isEmpty { status = "剪贴板为空" }
            else { translate() }
        } else {
            source = ""
            status = "剪贴板中没有文本或图片"
        }
    }

    func openImage() {
        guard !busy else { status = "请等待当前任务完成"; return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { self?.image(try Data(contentsOf: url), translate: false) }
            catch { self?.status = "无法打开图片：" + error.localizedDescription }
        }
    }

    func image(_ data: Data, translate: Bool) {
        guard !busy else { status = "请等待当前任务完成"; return }
        let ocr = settings.Ocr
        let stream = settings.StreamOutput
        if translate && ocr.Provider == "vision" && ocr.TranslateImage {
            directImage(data, settings: ocr, stream: stream)
            return
        }
        status = "正在识别文字…"
        var shouldTranslate = false
        launch({
            do {
                let text = try await OCR.recognize(data, settings: ocr, chat: self.chat, stream: stream) {
                    await self.setRecognized($0)
                }
                try Task.checkCancellation()
                self.source = text
                if text.trimmed.isEmpty { self.status = "未识别到文字" }
                else if translate {
                    shouldTranslate = true
                } else {
                    self.stopSpeaking()
                    self.cards = [ResultCard(id: UUID().uuidString,
                        result: Translation(ServiceName: "识别结果 · " + OCR.name(ocr.Provider), Text: text), isOCR: true)]
                    self.status = ""
                }
            } catch {
                self.status = Task.isCancelled ? "已取消" : "识别失败：" + error.localizedDescription
            }
        }, then: { if shouldTranslate { self.translate() } })
    }

    private func directImage(_ data: Data, settings ocr: OCRSettings, stream: Bool) {
        let language = target == "自动"
            ? "\(settings.PrimaryLanguage)（如果图片中的文字已经是 \(settings.PrimaryLanguage)，则翻译为 \(settings.SecondaryLanguage)）"
            : target
        let name = "图片翻译 · " + ocr.Model
        let id = UUID().uuidString
        stopSpeaking()
        cards = []
        savedRun = nil
        source = ""
        shownTarget = target == "自动" ? displayTarget(language) : target
        status = "正在翻译图片…"
        beginCard(id, name: name)
        launch {
            async let recognition = self.recognizeImageSource(data, settings: ocr, stream: stream)
            await self.translateImageCard(id, data: data, language: language, settings: ocr, stream: stream)
            let recognitionError = await recognition
            if Task.isCancelled { self.status = "已取消"; return }
            if self.cards.first?.result.Error != nil { self.status = "图片翻译失败"; return }
            self.status = recognitionError.map { "原文识别失败：" + $0 } ?? ""
            // Text streamed before a failed recognition is incomplete, so history keeps the placeholder.
            self.runSource = recognitionError != nil || self.source.trimmed.isEmpty ? "（图片）" : self.source
            self.saveRun()
        }
    }

    private func translateImageCard(_ id: String, data: Data, language: String, settings: OCRSettings, stream: Bool) async {
        let start = ContinuousClock.now
        do {
            let prompt = OCR.translationPrompt.replacingOccurrences(of: "{target}", with: language)
            let answer = try await OCR.vision(data, prompt: prompt, settings: settings, chat: chat, stream: stream,
                                             partial: { await self.updatePartial(id, $0) })
            try Task.checkCancellation()
            guard !answer.text.trimmed.isEmpty else { throw MessageError("未返回译文") }
            finishCard(id, answer: ChatAnswer(text: answer.text.trimmed, first: answer.first), start: start)
        } catch {
            failCard(id, error: error, start: start)
        }
    }

    private func recognizeImageSource(_ data: Data, settings: OCRSettings, stream: Bool) async -> String? {
        do {
            source = try await OCR.recognize(data, settings: settings, chat: chat, stream: stream) {
                await self.setRecognized($0)
            }
            return nil
        } catch { return error.localizedDescription }
    }

    private func setRecognized(_ value: String) { source = value }

    func capture(translate: Bool) {
        guard !busy else { status = "请等待当前任务完成"; return }
        guard CGPreflightScreenCaptureAccess() else {
            showMain()
            status = "请在系统设置中授予随手译屏幕录制权限"
            return
        }
        hideMain()
        var picture: Data?
        launch({
            do {
                try await Task.sleep(for: .milliseconds(120))
                picture = try await ScreenSelection.capture()
                self.showMain()
                if picture == nil { self.status = "" }
            } catch {
                self.showMain()
                self.status = Task.isCancelled ? "已取消" : "截图失败：" + error.localizedDescription
            }
        }, then: { if let picture { self.image(picture, translate: translate) } })
    }

    func selection() {
        guard !busy else { status = "请等待当前任务完成"; return }
        var shouldTranslate = false
        launch({
            do {
                let text = try await SelectionReader.read(copyHint: self.settings.Shortcuts.copyHint)
                self.showMain()
                self.source = text
                shouldTranslate = !text.trimmed.isEmpty
                if !shouldTranslate { self.status = "未获取到选中的文字" }
            } catch {
                self.showMain()
                self.status = Task.isCancelled ? "已取消" : error.localizedDescription
            }
        }, then: { if shouldTranslate { self.translate() } })
    }

    static func speechLanguage(_ text: String) -> String {
        // U+30FB also separates transliterated names in Chinese text.
        let scalars = text.unicodeScalars.filter { $0.value != 0x30FB }
        for (range, language) in [(UInt32(0x3040)...0x30FF, "ja-JP"), (0xAC00...0xD7AF, "ko-KR"),
                                  (0x3400...0x9FFF, "zh-CN"), (0x0400...0x04FF, "ru-RU")] {
            if scalars.contains(where: { range.contains($0.value) }) { return language }
        }
        return "en-US"
    }

    func say(_ text: String, id: String, markdown: Bool, volume: Float = 1) {
        if speaking == id { stopSpeaking(); return }
        stopSpeaking()
        let text = markdown ? MarkdownContent.plainText(text) : text
        guard !text.trimmed.isEmpty else { return }
        let voice = AVSpeechUtterance(string: text)
        voice.voice = AVSpeechSynthesisVoice(language: Self.speechLanguage(text))
        voice.volume = volume
        if speech == nil {
            speech = AVSpeechSynthesizer()
            speech?.delegate = self
        }
        utterance = voice
        speaking = id
        speech?.speak(voice)
    }

    func stopSpeaking() {
        utterance = nil
        speaking = nil
        speech?.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let identity = ObjectIdentifier(utterance)
        Task { @MainActor in
            if self.utterance.map(ObjectIdentifier.init) == identity {
                self.utterance = nil
                self.speaking = nil
            }
        }
    }
}

@MainActor
func copyText(_ text: String) {
    guard !text.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
