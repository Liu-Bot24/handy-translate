import SwiftUI

struct MainView: View {
    @ObservedObject var app: Workspace
    @Environment(\.colorScheme) private var scheme
    @FocusState private var editorFocused: Bool
    @ViewState private var editingMarkdown = false
    var fixture = false
    private var keys: ShortcutSettings { app.settings.Shortcuts }
    /// The window margin right of the cards, where both scroll bars sit.
    static let gutter: CGFloat = 20
    /// Every card has the same corners.
    static let cardRadius: CGFloat = 14

    var body: some View {
        let p = Palette(scheme)
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HeaderBar("随手译", fixture: fixture) {
                    ModelPicker(app: app).padding(.trailing, 2)
                    IconButton(icon: "pin", tip: app.pinned ? "取消置顶" : "窗口置顶",
                               active: app.pinned, action: app.togglePin)
                    IconButton(icon: "clock.arrow.circlepath", tip: "历史与收藏", action: app.showHistory)
                    IconButton(icon: "paintbrush", tip: "清除当前面板", action: app.clear).disabled(app.busy)
                    IconButton(icon: "gearshape", tip: "设置", action: app.showSettings)
                }
                composer(p, narrow: geometry.size.width < 720)
                    .padding(.top, 6)
                Text(app.status.isEmpty ? " " : app.status)
                    .font(.ht(12.5)).foregroundStyle(p.muted)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 26).padding(.top, 9).padding(.bottom, 11)
                    .accessibilityHidden(app.status.isEmpty)
                let visible = app.cards.filter { !$0.dismissed }
                if visible.isEmpty { empty(p) }
                else {
                    // The list starts 10 points above its first card so that card's shadow is drawn whole, and cards
                    // scrolled past either edge fade out instead of ending in a hard line.
                    SlimScrollView(trailingInset: 0) {
                        LazyVStack(spacing: 12) {
                            ForEach(visible) { card in resultCard(card, p) }
                        }
                        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 18)
                    }
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 10)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 10)
                        }
                    }
                    .padding(.top, -10)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(p.text)
        .tint(p.accent)
        .background(p.bg)
        .onChange(of: editorFocused) { _, focused in
            if !focused { editingMarkdown = false }
        }
        .onChange(of: app.source) { _, source in
            if source.isEmpty { editingMarkdown = false }
        }
        .onChange(of: app.focusRequest) { _, _ in
            if !app.busy && !(app.settings.MarkdownSource && !app.source.isEmpty) { editorFocused = true }
        }
    }

    private func composer(_ p: Palette, narrow: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(p.faint).frame(width: 8, height: 8)
                Text("原文").font(.ht(13, heading: true)).foregroundStyle(p.muted)
                Spacer()
                IconButton(icon: "M", tip: "Markdown 渲染", active: app.settings.MarkdownSource, literal: true) {
                    editingMarkdown = false
                    app.changeSettings { $0.MarkdownSource.toggle() }
                }
                IconButton(icon: "doc.on.doc", tip: "复制") { copyText(app.source) }
                speaker(app.source, id: "source", markdown: app.settings.MarkdownSource)
            }
            .padding(.leading, 18).padding(.trailing, 5).padding(.top, 9)
            sourceArea(p)
            HStack(spacing: 4) {
                tool("list.clipboard", "剪贴板翻译", "翻译剪贴板文本或图片" + keys.hint(.clipboard), narrow: narrow) { app.clipboard() }
                tool("crop", "截图翻译", "截图翻译" + keys.hint(.capture), narrow: narrow) { app.capture(translate: true) }
                tool("text.viewfinder", "截图 OCR", "截图识别文字" + keys.hint(.captureOCR), narrow: narrow) { app.capture(translate: false) }
                tool("photo", "图片 OCR", "识别图片文件中的文字", narrow: narrow, action: app.openImage)
                Spacer(minLength: 4)
                Text("译为").font(.ht(12.5)).foregroundStyle(p.faint)
                SelectField(value: $app.target, items: (["自动"] + Settings.languages).map { ($0, $0) })
                    .frame(width: narrow ? 105 : 118)
                if app.busy {
                    TextButton(title: "取消", icon: "xmark", kind: .outline, minWidth: 92, action: app.cancelOrHide)
                        .help("取消 (Esc)")
                } else {
                    TextButton(title: "翻译", icon: "arrowtriangle.right", kind: .primary, minWidth: 92, action: app.translate)
                        .help("翻译 (⌘↩)")
                }
            }.padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 6)
        }
        .overlay(alignment: .bottom) {
            if app.busy {
                BusyIndicator(fixture: fixture).frame(height: 2).padding(.horizontal, 12)
            }
        }
        .card(p, radius: Self.cardRadius, shadow: true)
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func sourceArea(_ p: Palette) -> some View {
        // The source reaches past the card's right edge into the window margin, where its scroll bar lines up with
        // the results' scroll bar; the text itself keeps to the card.
        if app.settings.MarkdownSource && !app.source.isEmpty && !editingMarkdown {
            ViewThatFits(in: .vertical) {
                MarkdownContent(text: app.source).fixedSize(horizontal: false, vertical: true).padding(.trailing, 22 + Self.gutter)
                SlimScrollView(trailingInset: 0) { MarkdownContent(text: app.source).padding(.trailing, 22 + Self.gutter) }.frame(height: 210)
            }
            .frame(maxHeight: 210, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 22).padding(.trailing, -Self.gutter)
            .frame(minHeight: 108, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { editingMarkdown = true }
        } else {
            ZStack(alignment: .topLeading) {
                if app.source.isEmpty {
                    Text("输入要翻译的文本").font(.ht(15)).foregroundStyle(p.faint)
                        .padding(.leading, 4).padding(.top, 2).allowsHitTesting(false)
                }
                if fixture {
                    Text(app.source).font(.ht(15)).lineSpacing(2)
                        .padding(.leading, 4).padding(.top, 2).padding(.trailing, 20 + Self.gutter)
                } else {
                    TextEditor(text: $app.source)
                        .font(.ht(15))
                        .scrollContentBackground(.hidden)
                        .background(SlimScrollBars(trailingInset: 20 + Self.gutter))
                        .focused($editorFocused)
                        .disabled(app.busy)
                        .accessibilityLabel("原文")
                        .onAppear {
                            if editingMarkdown { editorFocused = true }
                        }
                }
            }
            .padding(.leading, 20).padding(.trailing, -Self.gutter)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: 108, alignment: .topLeading)
        }
    }

    private func tool(_ icon: String, _ title: String, _ tip: String, narrow: Bool, action: @escaping () -> Void) -> some View {
        TextButton(title: narrow ? "" : title, icon: icon, height: 32, action: action)
            .help(tip).accessibilityLabel(title)
    }

    private func speaker(_ text: String, id: String, markdown: Bool) -> some View {
        let on = app.speaking == id
        return IconButton(icon: on ? "stop.fill" : "speaker.wave.2", tip: on ? "停止朗读" : "朗读", active: on) {
            app.say(text, id: id, markdown: markdown)
        }
    }

    private func empty(_ p: Palette) -> some View {
        VStack(spacing: 13) {
            BrandMark(size: 44).opacity(0.9)
            Text(keys.combo(.selection).map { "选中文字，按 \($0.label) 翻译" } ?? "选中文字，在菜单栏选「划词翻译」")
                .font(.ht(15, heading: true))
            Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 8) {
                GridRow { shortcut(.capture, p); shortcut(.captureOCR, p) }
                GridRow { shortcut(.clipboard, p); shortcut(.input, p) }
            }.padding(.top, 11)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 24)
    }

    private func shortcut(_ key: Shortcut, _ p: Palette) -> some View {
        HStack(spacing: 10) {
            KeyLabel(label: keys.combo(key)?.label ?? "未设置")
            Text(key.title).font(.ht(12.5)).foregroundStyle(p.muted)
        }
    }

    private func resultCard(_ card: ResultCard, _ p: Palette) -> some View {
        let result = card.result
        let failed = result.Error != nil
        let retryable = (failed || card.cancelled) && card.service != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Button {
                    if retryable { app.retry(card.id) }
                    else if !failed && !card.generating { app.fold(card.id) }
                } label: {
                    HStack(spacing: 8) {
                        if failed || card.isOCR {
                            Image(systemName: failed ? "xmark.circle" : "text.viewfinder")
                                .font(.ht(13)).foregroundStyle(failed ? p.danger : p.accent)
                        } else {
                            Circle().fill(Palette.badge(result.ServiceName)).frame(width: 8, height: 8)
                        }
                        Text(result.ServiceName).font(.ht(13, heading: true))
                            .foregroundStyle(failed ? p.danger : p.muted).lineLimit(1)
                        if let timing = result.timing, !card.cancelled {
                            Text(timing).font(.ht(11.5)).foregroundStyle(p.faint).lineLimit(1).layoutPriority(1)
                        }
                        if card.generating || card.cancelled {
                            Text(card.cancelled ? "已取消" : "正在生成…")
                                .font(.ht(12)).foregroundStyle(p.faint).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(card.generating || (failed && !retryable) || (retryable && app.busy))
                .accessibilityHint(retryable ? "点击重试" : card.folded ? "展开" : "折叠")
                if card.service != nil && !card.generating {
                    SwitchModelButton(app: app, card: card, highlighted: result.warning != nil && !failed)
                }
                if failed || card.cancelled {
                    IconButton(icon: "xmark", tip: "关闭") { app.dismiss(card.id) }
                } else if !card.generating {
                    // OCR output is shown and read as recognized, never as Markdown.
                    if !card.isOCR {
                        IconButton(icon: "M", tip: "Markdown 渲染", active: app.settings.MarkdownResults, literal: true) {
                            app.changeSettings { $0.MarkdownResults.toggle() }
                        }
                    }
                    IconButton(icon: "doc.on.doc", tip: "复制") { copyText(result.Text) }
                    speaker(result.Text, id: card.id, markdown: app.settings.MarkdownResults && !card.isOCR)
                }
            }
            if let error = result.Error {
                Text(error).font(.ht(13)).foregroundStyle(p.danger)
            } else if card.generating, !card.folded, let stream = card.stream {
                StreamingCardText(stream: stream).textSelection(.enabled)
            } else if !result.Text.isEmpty {
                FoldedContent(folded: card.folded) {
                    if app.settings.MarkdownResults && !card.generating && !card.isOCR {
                        MarkdownContent(text: result.Text)
                    } else {
                        Text(result.Text).font(.ht(15)).lineSpacing(2)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }
            }
            if let warning = result.warning, !failed, !card.generating {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").font(.outline(12))
                    Text(warning).font(.ht(12.5))
                }.foregroundStyle(p.warning)
            }
        }
        .padding(.leading, 18).padding(.trailing, 13).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(p, radius: Self.cardRadius, shadow: !failed, failed: failed)
        .contentShape(RoundedRectangle(cornerRadius: Self.cardRadius))
        .onTapGesture { if retryable { app.retry(card.id) } }
        .pointCursor(retryable && !app.busy)
        .help(retryable ? "点击重试" : "")
    }
}

/// The title bar button that shows which services translate; it opens their list.
private struct ModelPicker: View {
    @ObservedObject var app: Workspace
    @Environment(\.colorScheme) private var scheme
    @ViewState private var opened = false

    var body: some View {
        let p = Palette(scheme)
        let chosen = app.settings.translatingServices
        let label = !app.settings.Services.contains(where: \.Enabled) ? "未启用服务"
            : chosen.count == 1 ? chosen[0].Name : "\(chosen.count) 个模型"
        Button { opened.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.stack.3d.up").font(.outline(13)).foregroundStyle(p.muted)
                Text(label).font(.ht(13)).foregroundStyle(p.text).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .leading).fixedSize()
                Image(systemName: "chevron.down").font(.ht(8)).foregroundStyle(p.faint)
            }
            .padding(.horizontal, 9).frame(height: 28)
        }
        .buttonStyle(HTButtonStyle(kind: .plain))
        .help(chosen.isEmpty ? "选择参与翻译的模型" : "参与翻译：" + chosen.map(\.Name).joined(separator: "、"))
        .accessibilityLabel("参与翻译的模型")
        .accessibilityValue(label)
        .popover(isPresented: $opened, arrowEdge: .bottom) {
            ModelMenu(app: app) { opened = false; app.showSettings() }
        }
    }
}

/// The enabled services with a tick for each one that translates. A click ticks or unticks and the list stays open,
/// so several can be changed at once; the last ticked one cannot be unticked.
struct ModelMenu: View {
    @ObservedObject var app: Workspace
    var manage: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @ViewState private var blocked = false

    var body: some View {
        let p = Palette(scheme)
        let enabled = app.settings.Services.filter(\.Enabled)
        MenuPanel(title: "参与翻译的模型（可多选）", manage: manage) {
            if enabled.isEmpty { MenuNote(text: "没有已启用的服务") }
            ForEach(enabled) { service in
                Button { blocked = !app.toggleService(service.Id) } label: {
                    HStack(spacing: 9) {
                        RoundedRectangle(cornerRadius: 4).fill(service.Selected ? p.accent : p.surface)
                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(service.Selected ? p.accent : p.strong) }
                            .overlay { if service.Selected { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) } }
                            .frame(width: 15, height: 15)
                        Circle().fill(Palette.badge(service.Name)).frame(width: 8, height: 8)
                        Text(service.Name).lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .font(.ht(13)).foregroundStyle(p.text).padding(.horizontal, 9).frame(minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(HTButtonStyle(kind: .plain, radius: 6))
                .help(service.Model)
                .accessibilityLabel(service.Name)
                .accessibilityAddTraits(service.Selected ? .isSelected : [])
            }
            if blocked {
                Text("至少保留一个参与翻译的模型").font(.ht(12)).foregroundStyle(p.warning).padding(.horizontal, 9).padding(.vertical, 2)
            }
        }
    }
}

/// A result's list of the other enabled services; choosing one translates the same text with it, in that card's place.
private struct SwitchModelButton: View {
    @ObservedObject var app: Workspace
    let card: ResultCard
    let highlighted: Bool
    @ViewState private var opened = false

    var body: some View {
        Button { opened.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.left.arrow.right").font(.outline(13))
                if highlighted { Text("换个模型").font(.ht(12.5)) }
            }
            .padding(.horizontal, highlighted ? 9 : 0).frame(minWidth: 30, minHeight: 28)
        }
        .buttonStyle(HTButtonStyle(kind: highlighted ? .selected : .plain))
        .help("换个模型重译")
        .accessibilityLabel("换个模型重译")
        .disabled(app.busy)
        .popover(isPresented: $opened, arrowEdge: .bottom) {
            let others = app.settings.Services.filter { $0.Enabled && $0.Id != card.service?.Id }
            MenuPanel(title: "用这段原文重译一次", manage: { opened = false; app.showSettings() }) {
                if others.isEmpty { MenuNote(text: "没有其他已启用的服务") }
                ForEach(others) { service in
                    MenuRow(help: service.Model, action: { opened = false; app.switchModel(card.id, to: service) }) {
                        Circle().fill(Palette.badge(service.Name)).frame(width: 8, height: 8)
                        Text(service.Name).lineLimit(1)
                    }
                    .accessibilityLabel(service.Name)
                }
            }
        }
    }
}

/// The frame shared by the popover lists: a faint title, the rows, then a way to the service settings.
struct MenuPanel<Rows: View>: View {
    let title: String
    let manage: () -> Void
    @ViewBuilder let rows: Rows
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Palette(scheme)
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.ht(12)).foregroundStyle(p.faint).padding(.horizontal, 9).padding(.top, 3).padding(.bottom, 3)
            rows
            Rectangle().fill(p.stroke).frame(height: 1).padding(.horizontal, 4).padding(.vertical, 4)
            MenuRow(action: manage) {
                Image(systemName: "gearshape").font(.outline(13)).foregroundStyle(p.muted).frame(width: 15)
                Text("管理服务…").foregroundStyle(p.muted)
            }
        }
        .padding(6).frame(width: 260).background(p.surface)
    }
}

private struct MenuRow<Label: View>: View {
    var help = ""
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) { label; Spacer(minLength: 4) }
                .font(.ht(13)).foregroundStyle(Palette(scheme).text).padding(.horizontal, 9).frame(minHeight: 30).contentShape(Rectangle())
        }
        .buttonStyle(HTButtonStyle(kind: .plain, radius: 6))
        .help(help)
    }
}

private struct MenuNote: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(text).font(.ht(12.5)).foregroundStyle(Palette(scheme).muted).padding(.horizontal, 9).padding(.vertical, 4)
    }
}

private struct FoldedContent<Content: View>: View {
    let folded: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if folded {
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                content.fixedSize(horizontal: false, vertical: true)
                    .frame(height: 96, alignment: .top).clipped()
                    .mask(alignment: .bottom) {
                        LinearGradient(stops: [.init(color: .black, location: 0.45),
                                               .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    }
            }.frame(maxHeight: 96, alignment: .topLeading)
        } else {
            content.fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct FrozenParagraph: View, Equatable {
    let text: String
    var body: some View {
        Text(text.isEmpty ? " " : text).font(.ht(15)).lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StreamingCardText: View {
    @ObservedObject var stream: CardStream

    var body: some View {
        if !stream.empty {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(stream.paragraphs.enumerated()), id: \.offset) { _, line in
                    FrozenParagraph(text: line).equatable()
                }
                if !stream.tail.isEmpty || !stream.paragraphs.isEmpty {
                    Text(stream.tail.isEmpty ? " " : stream.tail).font(.ht(15)).lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct BusyIndicator: View {
    @Environment(\.colorScheme) private var scheme
    let fixture: Bool
    @ViewState private var moving = false

    var body: some View {
        GeometryReader { geometry in
            let p = Palette(scheme)
            if fixture {
                Capsule().fill(p.accent).frame(width: geometry.size.width * 0.28)
            } else {
                Capsule().fill(p.accent).frame(width: geometry.size.width * 0.28)
                    .offset(x: (moving ? 1.0 : -0.28) * geometry.size.width)
                    .onAppear {
                        moving = false
                        withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                            moving = true
                        }
                    }
                    .clipped()
            }
        }
    }
}
