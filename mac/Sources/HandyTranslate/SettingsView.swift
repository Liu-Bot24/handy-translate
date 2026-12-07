import SwiftUI

struct SettingsView: View {
    @ObservedObject var app: Workspace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.windowChrome) private var chrome
    @ViewState var draft: Settings
    @ViewState var tab: Int
    @ViewState private var expanded: Set<String>
    @ViewState private var edits: [String: String] = [:]
    @ViewState private var error = ""
    @ViewState private var shortcutError = ""
    let fixture: Bool
    let close: () -> Void
    private var visionLanguages: [(String, String)] {
        let chinese = Locale(identifier: "zh-Hans")
        let codes = Set(OCR.languages() + ["zh-Hans", draft.Ocr.Language]).filter { !$0.isEmpty }
        return codes.sorted().map { code in
            let name = code == "zh-Hans" ? "简体中文" : chinese.localizedString(forIdentifier: code)
            return (code, name.map { "\($0)（\(code)）" } ?? code)
        }
    }
    private let visionKey = "_vision"

    init(app: Workspace, tab: Int = 0, fixture: Bool = false, close: @escaping () -> Void) {
        self.app = app
        self.fixture = fixture
        self.close = close
        _draft = ViewState(initialValue: app.settings)
        _tab = ViewState(initialValue: tab)
        _expanded = ViewState(initialValue: Set(app.settings.Services.prefix(1).map(\.id)))
    }

    var body: some View {
        let p = Palette(scheme)
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 24) {
                // Like System Settings: the window buttons sit over the sidebar.
                VStack(spacing: 2) {
                    tabButton(0, "翻译服务", "character.bubble", p)
                    tabButton(1, "图片识别", "photo", p)
                    tabButton(2, "常规", "gearshape", p)
                    tabButton(3, "关于", "info.circle", p)
                }
                .frame(width: 164).padding(.horizontal, 12).padding(.top, chrome.height + 8)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .top) {
                    Color.clear.frame(height: chrome.height).background(WindowDragArea().allowsHitTesting(false))
                }
                .background(alignment: .topLeading) {
                    if fixture { WindowButtonsFixture().frame(height: chrome.height) }
                }
                .background(p.sidebar)
                .overlay(alignment: .trailing) { Rectangle().fill(p.stroke).frame(width: 1) }
                SlimScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch tab {
                        case 0: services(p)
                        case 1: ocr(p)
                        case 2: general(p)
                        default: about(p)
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.trailing, 40).padding(.top, 4).padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.id(tab).padding(.top, chrome.height)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            Divider().overlay(p.stroke)
            HStack(spacing: 10) {
                Text(error).font(.ht(12.5)).foregroundStyle(p.danger).lineLimit(2)
                Spacer()
                TextButton(title: "取消", kind: .outline, minWidth: 88, action: close)
                TextButton(title: "保存", kind: .primary, minWidth: 88, action: save)
            }.padding(.horizontal, 20).padding(.vertical, 12).background(p.surface)
        }
        .foregroundStyle(p.text)
        .background(p.bg)
        .tint(p.accent)
        .toggleStyle(HTSwitch())
    }

    private func tabButton(_ index: Int, _ title: String, _ icon: String, _ p: Palette) -> some View {
        Button { tab = index } label: {
            HStack(spacing: 9) {
                ToolbarGlyph(name: icon).frame(width: 15)
                Text(title)
                Spacer()
            }
            .font(.ht(13)).padding(.horizontal, 11).frame(height: 38)
            .background(tab == index ? p.hover : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .leading) {
                if tab == index { Capsule().fill(p.accent).frame(width: 3, height: 16) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func title(_ title: String, _ note: String? = nil, _ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.ht(20, heading: true))
            if let note { Text(note).font(.ht(12.5)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func section<Content: View>(_ title: String, note: String? = nil, _ p: Palette,
                                       @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.ht(14, heading: true))
                if let note { Text(note).font(.ht(12.5)).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true) }
            }
            content()
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading).card(p)
    }

    private func services(_ p: Palette) -> some View {
        Group {
            title("翻译服务", "启用的服务会出现在主窗口右上角的模型列表里，在那里勾选这次参与翻译的服务。支持 OpenAI 兼容接口。", p)
            ForEach($draft.Services) { $service in serviceCard($service, p) }
            Button {
                let service = Service(Name: "新服务", Endpoint: "", Model: "")
                draft.Services.append(service)
                expanded.insert(service.id)
            } label: {
                Label("添加翻译服务", systemImage: "plus").font(.ht(13))
                    .foregroundStyle(p.accentText).frame(maxWidth: .infinity).frame(height: 44)
                    .overlay { RoundedRectangle(cornerRadius: 12)
                        .stroke(p.strong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func serviceCard(_ service: Binding<Service>, _ p: Palette) -> some View {
        let value = service.wrappedValue
        let id = value.id
        let name = value.Name.trimmed.isEmpty ? "新服务" : value.Name.trimmed
        let host = URLComponents(string: value.Endpoint.trimmed)?.host ?? "未填写地址"
        let model = value.Model.trimmed.isEmpty ? "未填写模型" : value.Model.trimmed
        let open = expanded.contains(id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { expanded.remove(id) } else { expanded.insert(id) }
            } label: {
                HStack(spacing: 12) {
                    Text(String(name.prefix(1))).font(.ht(13, heading: true)).foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(Palette.badge(name), in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.ht(14, heading: true)).lineLimit(1)
                        Text(model + " · " + host).font(.ht(11.5)).foregroundStyle(p.faint).lineLimit(1)
                    }
                    Spacer()
                    Text(value.Enabled ? "已启用" : "未启用").font(.ht(11.5))
                        .foregroundStyle(value.Enabled ? p.accentText : p.muted)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(value.Enabled ? p.soft : p.alt, in: Capsule())
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.ht(9)).foregroundStyle(p.muted).padding(.horizontal, 5)
                }
                .padding(.horizontal, 17).frame(height: 62).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                Divider().overlay(p.stroke)
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("启用", isOn: service.Enabled)
                    field("名称", service.Name, "例如 我的翻译服务", p)
                    field("接口地址", service.Endpoint, "https://api.example.com/v1/chat/completions", p)
                    ModelField(chat: app.chat, model: service.Model, endpoint: service.Endpoint,
                               reference: value.ProtectedApiKey, edit: edits[id], hint: "例如 example-model")
                    secret(id, reference: value.ProtectedApiKey, p)
                    HStack(spacing: 8) {
                        TextButton(title: "复制服务", icon: "doc.on.doc") { duplicate(value) }
                        TextButton(title: "删除服务", icon: "trash", kind: .danger) {
                            draft.Services.removeAll { $0.id == id }
                            edits[id] = nil
                            expanded.remove(id)
                        }
                    }
                }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 16)
            }
        }.card(p)
    }

    private func ocr(_ p: Palette) -> some View {
        Group {
            title("图片识别与翻译",
                  "用于截图翻译、截图 OCR、图片 OCR 和剪贴板图片。视觉模型在线识别和翻译，图片会发送到所配置的服务；Apple Vision 和 Tesseract 在本机识别文字，翻译时再交给翻译服务。", p)
            section("处理方式", p) {
                SelectField(value: $draft.Ocr.Provider,
                            items: [("vision", "视觉模型（在线）"), ("apple", "Apple Vision（本机）"), ("tesseract", "Tesseract（本机）")],
                            height: 38)
            }
            section("设置", p) {
                switch draft.Ocr.Provider {
                case "apple":
                    label("识别语言", p) {
                        SelectField(value: $draft.Ocr.Language, items: visionLanguages)
                    }
                    note("使用 macOS 自带的 Apple Vision，可离线识别文字。", p)
                case "tesseract":
                    field("程序路径", $draft.Ocr.TesseractPath, "/opt/homebrew/bin/tesseract", p)
                    field("识别语言", $draft.Ocr.TesseractLanguages, "例如 chi_sim+eng", p)
                default:
                    note("默认使用哔哩哔哩 Index-Translate 免费接口（\(Builtin.vision)），无需 API Key；也可以换成其他支持图片输入的 OpenAI 兼容接口。", p)
                    field("接口地址", $draft.Ocr.Endpoint, "https://…/v1/chat/completions", p)
                    ModelField(chat: app.chat, model: $draft.Ocr.Model, endpoint: $draft.Ocr.Endpoint,
                               reference: draft.Ocr.ProtectedApiKey, edit: edits[visionKey], hint: "需支持图片输入")
                    secret(visionKey, reference: draft.Ocr.ProtectedApiKey, p)
                    Toggle("截图翻译和剪贴板图片由模型直接翻译", isOn: $draft.Ocr.TranslateImage).padding(.top, 5)
                    note("模型同时识别出原文，填入原文框并保存到历史。关闭后先识别文字，再交给翻译服务翻译。", p)
                    TextButton(title: "恢复默认接口", kind: .outline) {
                        draft.Ocr.Endpoint = Builtin.endpoint
                        draft.Ocr.Model = Builtin.vision
                        edits[visionKey] = ""
                    }
                }
            }
        }
    }

    private func general(_ p: Palette) -> some View {
        Group {
            title("常规", nil, p)
            section("翻译历史", p) { Toggle("保存翻译历史", isOn: $draft.SaveHistory) }
            section("流式输出", p) {
                Toggle("边生成边显示译文", isOn: $draft.StreamOutput)
                note("结果卡片同时显示首字用时和完成用时。不支持流式输出的服务会自动改用普通请求。", p)
            }
            section("自动目标语言", note: "原文是主要语言时译为次要语言，否则译为主要语言。", p) {
                HStack(alignment: .top, spacing: 16) {
                    LanguageField(title: "主要语言", value: $draft.PrimaryLanguage)
                    LanguageField(title: "次要语言", value: $draft.SecondaryLanguage)
                }
            }
            let warning = app.conflicts.isEmpty ? "" : "标为“被占用”的快捷键已被其他程序使用，请换一个组合键，或关闭占用它的程序后重启随手译。"
            section("快捷键", note: "点击快捷键后按下新的组合键，需包含 ⌃、⌥ 或 ⌘；按 Delete 关闭该快捷键，按 Esc 取消。" + warning, p) {
                VStack(spacing: 0) {
                    ForEach(Shortcut.allCases) { key in
                        // "Taken" describes the saved shortcut, not one just recorded.
                        let taken = app.conflicts.contains(key) && draft.Shortcuts[key] == app.settings.Shortcuts[key]
                        shortcutRow(key.title, taken, p) {
                            ShortcutRecorder(value: $draft.Shortcuts[key], pause: { app.pauseShortcuts($0) },
                                             failure: { shortcutError = $0 })
                        }
                        Divider().overlay(p.stroke)
                    }
                    shortcutRow("翻译输入内容", false, p) { KeyLabel(label: "⌘↩", width: 70) }
                    Divider().overlay(p.stroke)
                    shortcutRow("取消 / 隐藏窗口", false, p) { KeyLabel(label: "Esc", width: 70) }
                }
                if !shortcutError.isEmpty { Text(shortcutError).font(.ht(12)).foregroundStyle(p.danger) }
            }
        }
    }

    private func shortcutRow<Key: View>(_ title: String, _ taken: Bool, _ p: Palette, @ViewBuilder key: () -> Key) -> some View {
        HStack {
            Text(title)
            Spacer()
            if taken { Text("被占用").foregroundStyle(p.danger) }
            key()
        }.font(.ht(13)).frame(height: 34)
    }

    private func about(_ p: Palette) -> some View {
        Group {
            title("关于", nil, p)
            HStack(alignment: .top, spacing: 18) {
                BrandMark(size: 56).padding(.top, 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text("随手译").font(.ht(18, heading: true))
                    Text("版本 " + Updater.text(app.updates.current)).font(.ht(12.5)).foregroundStyle(p.muted).padding(.top, 3)
                    Text("选中文字按下快捷键就能翻译，支持多模型对照、截图翻译和本机文字识别。")
                        .font(.ht(13)).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
                    HStack(spacing: 4) {
                        ForEach(Updater.links.indices, id: \.self) { index in
                            let (name, url) = Updater.links[index]
                            TextButton(title: name, icon: "arrow.up.right.square", height: 30) { NSWorkspace.shared.open(url) }
                                .help(url.absoluteString)
                        }
                    }.padding(.top, 10).padding(.leading, -10)
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading).card(p)
            section("更新", note: "检查 GitHub 上的最新版本。自动更新打开时，新版本下载并校验后，会在窗口都关闭、没有任务进行时自动安装，并在菜单栏重新启动；设置、API Key 和历史都会保留。", p) {
                Toggle("自动更新", isOn: $draft.AutoUpdate)
                UpdateControls(updates: app.updates, install: { app.installUpdate() })
            }
        }
    }

    private func field(_ name: String, _ value: Binding<String>, _ hint: String, _ p: Palette) -> some View {
        label(name, p) { SettingsTextField(value: value, hint: hint, name: name) }
    }

    private func label<Content: View>(_ name: String, _ p: Palette, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.ht(12.5)).foregroundStyle(p.muted)
            content()
        }
    }

    private func note(_ text: String, _ p: Palette) -> some View {
        Text(text).font(.ht(12)).foregroundStyle(p.faint).fixedSize(horizontal: false, vertical: true)
    }

    private func secret(_ id: String, reference: String, _ p: Palette) -> some View {
        label("API Key", p) {
            HStack(spacing: 7) {
                SecureField(reference.isEmpty || edits[id] == "" ? "" : "••••••••",
                            text: Binding(get: { edits[id] ?? "" }, set: { edits[id] = $0 }))
                    .textFieldStyle(.plain).font(.ht(13)).padding(.horizontal, 12)
                    .frame(height: 34).modifier(FieldBorder(p: p)).accessibilityLabel("API Key")
                if !reference.isEmpty && edits[id] == nil {
                    TextButton(title: "清除", kind: .outline) { edits[id] = "" }
                }
            }
        }
    }

    private func duplicate(_ service: Service) {
        guard let index = draft.Services.firstIndex(where: { $0.id == service.id }) else { return }
        var copy = service
        copy.Id = Service().Id
        copy.Name = (service.Name.trimmed.isEmpty ? "新服务" : service.Name.trimmed) + " 副本"
        edits[copy.id] = edits[service.id]
        draft.Services.insert(copy, at: index + 1)
        expanded.insert(copy.id)
    }

    private func save() {
        var next = draft
        var created: [String] = []
        do {
            try validate(&next)
            for index in next.Services.indices {
                if let value = edits[next.Services[index].id] {
                    let reference = try Keychain.save(value)
                    next.Services[index].ProtectedApiKey = reference
                    if !reference.isEmpty { created.append(reference) }
                }
            }
            if let value = edits[visionKey] {
                let reference = try Keychain.save(value)
                next.Ocr.ProtectedApiKey = reference
                if !reference.isEmpty { created.append(reference) }
            }
            // History and main-window preferences can change while the editor is open.
            next.HistoryView = app.settings.HistoryView
            next.MarkdownSource = app.settings.MarkdownSource
            next.MarkdownResults = app.settings.MarkdownResults
            try app.setSettings(next)
            close()
        } catch {
            for reference in created { Keychain.remove(reference) }
            self.error = "无法保存：" + error.localizedDescription
        }
    }

    private func validate(_ value: inout Settings) throws {
        value.PrimaryLanguage = value.PrimaryLanguage.trimmed
        value.SecondaryLanguage = value.SecondaryLanguage.trimmed
        guard !value.PrimaryLanguage.isEmpty && !value.SecondaryLanguage.isEmpty else {
            throw MessageError("请填写自定义语言名称")
        }
        guard value.PrimaryLanguage != value.SecondaryLanguage else { throw MessageError("主要语言和次要语言不能相同") }
        guard value.Services.filter(\.Enabled).count <= 12 else { throw MessageError("最多同时启用 12 个翻译服务") }
        for index in value.Services.indices {
            value.Services[index].Name = value.Services[index].Name.trimmed
            value.Services[index].Model = value.Services[index].Model.trimmed
            value.Services[index].Endpoint = value.Services[index].Endpoint.trimmed
            let service = value.Services[index]
            guard service.Enabled else { continue }
            guard !service.Name.isEmpty && !service.Model.isEmpty else { throw MessageError("请填写服务名称和模型") }
            _ = try ChatAPI.endpoint(service.Endpoint)
        }
        if value.Ocr.Provider == "vision" {
            value.Ocr.Endpoint = value.Ocr.Endpoint.trimmed
            value.Ocr.Model = value.Ocr.Model.trimmed
            guard !value.Ocr.Model.isEmpty else { throw MessageError("请填写视觉模型名称") }
            _ = try ChatAPI.endpoint(value.Ocr.Endpoint)
        }
    }
}

private struct FieldBorder: ViewModifier {
    let p: Palette
    func body(content: Content) -> some View {
        content.background(p.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(p.strong).allowsHitTesting(false) }
    }
}

private struct SettingsTextField: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var value: String
    var hint: String
    var name: String

    var body: some View {
        TextField(hint, text: $value).textFieldStyle(.plain).font(.ht(13))
            .padding(.horizontal, 12).frame(height: 34)
            .modifier(FieldBorder(p: Palette(scheme))).accessibilityLabel(name)
    }
}

private struct LanguageField: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @Binding var value: String
    @ViewState private var custom = false

    var body: some View {
        let shown = custom || !Settings.languages.contains(value) ? "自定义…" : value
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.ht(12.5)).foregroundStyle(Palette(scheme).muted)
            SelectField(value: Binding(get: { shown }, set: {
                custom = $0 == "自定义…"
                value = custom ? "" : $0
            }), items: (Settings.languages + ["自定义…"]).map { ($0, $0) })
            if shown == "自定义…" { SettingsTextField(value: $value, hint: "输入语言名称", name: title) }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct ModelField: View {
    @Environment(\.colorScheme) private var scheme
    let chat: ChatAPI
    @Binding var model: String
    @Binding var endpoint: String
    let reference: String
    let edit: String?
    let hint: String
    @ViewState private var items: [String] = []
    @ViewState private var chosen = ""
    @ViewState private var status = ""
    @ViewState private var load: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("模型").font(.ht(12.5)).foregroundStyle(Palette(scheme).muted)
            HStack(spacing: 8) {
                SettingsTextField(value: $model, hint: hint, name: "模型")
                TextButton(title: "读取模型", icon: "arrow.clockwise", kind: .outline, minWidth: 104, action: fetch)
                    .disabled(load != nil).help("从接口读取可用模型")
            }
            if !items.isEmpty {
                SelectField(value: $chosen, items: [("", "选择模型")] + items.map { ($0, $0) })
                    .onChange(of: chosen) { _, value in if !value.isEmpty { model = value } }
                    // A hand-edited model no longer matches the list choice, so picking it again applies it.
                    .onChange(of: model) { _, value in if chosen != value { chosen = items.contains(value) ? value : "" } }
            }
            if !status.isEmpty { Text(status).font(.ht(12)).foregroundStyle(Palette(scheme).muted) }
        }
        .onDisappear { load?.cancel(); load = nil }
    }

    private func fetch() {
        items = []
        chosen = ""
        status = "正在读取模型列表…"
        let url = endpoint
        load = Task {
            defer { load = nil }
            do {
                let key = try edit.map(\.trimmed) ?? Keychain.read(reference)
                let models = try await chat.models(endpoint: url, key: key)
                try Task.checkCancellation()
                items = models
                status = "共 \(models.count) 个模型，从下拉框选择即可填入"
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}

/// Check and install buttons with the update status; follows the shared update state while the page is open.
private struct UpdateControls: View {
    @ObservedObject var updates: UpdateState
    let install: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        HStack(spacing: 10) {
            TextButton(title: "检查更新", icon: "arrow.clockwise", kind: .outline) { updates.check() }
                .disabled(updates.busy || updates.phase == .ready)
            if updates.phase == .ready {
                TextButton(title: "立即更新", kind: .primary, action: install)
                    .help("关闭随手译并安装新版本，完成后自动重新打开。未保存的设置更改不会保留。")
            }
            Text(updates.status).font(.ht(12.5)).foregroundStyle(updates.phase == .failed ? p.danger : p.muted)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}