import SwiftUI

struct MainView: View {
    @ObservedObject var app: Workspace
    @Environment(\.colorScheme) private var scheme
    @FocusState private var editorFocused: Bool
    @ViewState private var editingMarkdown = false
    var fixture = false
    private var keys: ShortcutSettings { app.settings.Shortcuts }

    var body: some View {
        let p = Palette(scheme)
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HeaderBar("随手译", fixture: fixture) {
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
                    SlimScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(visible) { card in resultCard(card, p) }
                        }
                        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 14)
                    }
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
        .card(p, radius: 14, shadow: true)
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func sourceArea(_ p: Palette) -> some View {
        if app.settings.MarkdownSource && !app.source.isEmpty && !editingMarkdown {
            ViewThatFits(in: .vertical) {
                MarkdownContent(text: app.source).fixedSize(horizontal: false, vertical: true)
                SlimScrollView { MarkdownContent(text: app.source) }.frame(height: 210)
            }
            .frame(maxHeight: 210, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 22)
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
                        .padding(.leading, 4).padding(.top, 2)
                } else {
                    TextEditor(text: $app.source)
                        .font(.ht(15))
                        .scrollContentBackground(.hidden)
                        .background(SlimScrollBars())
                        .focused($editorFocused)
                        .disabled(app.busy)
                        .accessibilityLabel("原文")
                        .onAppear {
                            if editingMarkdown { editorFocused = true }
                        }
                }
            }
            .padding(.horizontal, 20)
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
        }
        .padding(.leading, 18).padding(.trailing, 13).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(p, radius: 12, shadow: !failed, failed: failed)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { if retryable { app.retry(card.id) } }
        .pointCursor(retryable && !app.busy)
        .help(retryable ? "点击重试" : "")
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
