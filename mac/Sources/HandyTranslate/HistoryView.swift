import SwiftUI

struct HistoryView: View {
    @ObservedObject var app: Workspace
    @Environment(\.colorScheme) private var scheme
    @ViewState private var selection: String?
    @ViewState private var favorites = false
    @ViewState private var confirmClear = false
    @ViewState private var clearIDs: [String] = []
    @ViewState private var deleteID: String?
    @ViewState private var confirmDelete = false
    let fixture: Bool
    let close: () -> Void

    private var entries: [HistoryEntry] {
        app.history.filter { !favorites || $0.Favorite }.sorted { $0.Time > $1.Time }
    }
    private var selected: HistoryEntry? { entries.first { $0.id == selection } ?? entries.first }
    private var view: String { app.settings.HistoryView }

    var body: some View {
        let p = Palette(scheme)
        VStack(spacing: 0) {
            HeaderBar("历史与收藏", fixture: fixture) {}.padding(.horizontal, -20)
            HStack {
                Button { favorites.toggle() } label: {
                    Label("仅看收藏", systemImage: favorites ? "star.fill" : "star")
                        .font(.ht(12.5)).padding(.horizontal, 12).frame(height: 34)
                }.buttonStyle(HTButtonStyle(kind: favorites ? .selected : .outline, radius: 17))
                Spacer()
                TextButton(title: "清空未收藏", icon: "trash", kind: .danger) {
                    clearIDs = app.history.filter { !$0.Favorite }.map(\.id)
                    confirmClear = true
                }
                    .disabled(!app.history.contains { !$0.Favorite })
            }.padding(.top, 6).padding(.bottom, 12)
            GeometryReader { geometry in
                HStack(spacing: 14) {
                    list(p).frame(width: min(290, geometry.size.width * 0.33))
                    details(p, compact: geometry.size.width < 760)
                }
            }
            Text(app.historyError.isEmpty
                 ? "\(app.history.count) 条记录，\(app.history.filter(\.Favorite).count) 条收藏"
                 : app.historyError)
                .font(.ht(12)).foregroundStyle(p.faint)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4).padding(.top, 10).padding(.bottom, 13)
        }
        .padding(.horizontal, 20)
        .foregroundStyle(p.text).background(p.bg).tint(p.accent)
        .confirmationDialog("清空历史", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清空未收藏", role: .destructive) {
                app.editHistory { entries in
                    guard entries.filter({ !$0.Favorite }).map(\.id) == clearIDs else {
                        throw MessageError("历史记录已变化，请重新确认要清空的记录")
                    }
                    entries.removeAll { !$0.Favorite }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空 \(clearIDs.count) 条未收藏的记录？")
        }
        .alert("删除记录", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) {
                if let deleteID { app.editHistory { $0.removeAll { $0.id == deleteID } } }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除这条记录？")
        }
    }

    private func list(_ p: Palette) -> some View {
        ZStack {
            if entries.isEmpty {
                Text(app.history.isEmpty ? "暂无记录" : "暂无收藏")
                    .foregroundStyle(p.faint).font(.ht(12.5))
            } else {
                SlimScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(entries) { item in
                            Button { selection = item.id } label: { row(item, p) }.buttonStyle(.plain)
                        }
                    }.padding(6)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).card(p, radius: 12)
    }

    private func row(_ entry: HistoryEntry, _ p: Palette) -> some View {
        let preview = view == "target" ? (entry.Results.first { $0.Error == nil }?.Text ?? entry.Source) : entry.Source
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(Self.date(entry.Time, format: "MM-dd HH:mm") + "  →  " + entry.Target)
                    .font(.ht(11.5)).foregroundStyle(p.faint).lineLimit(1)
                Spacer()
                if entry.Favorite { Image(systemName: "star.fill").font(.ht(11)).foregroundStyle(p.star) }
            }
            Text(preview.replacingOccurrences(of: "\n", with: " ")).font(.ht(13)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 11).padding(.vertical, 10)
            .background(selected?.id == entry.id ? p.soft : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }

    private func details(_ p: Palette, compact: Bool) -> some View {
        ZStack {
            if let entry = selected {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 3) {
                        Text(Self.date(entry.Time, format: "yyyy-MM-dd HH:mm") + " · 译为 " + entry.Target)
                            .font(.ht(11.5)).foregroundStyle(p.faint).lineLimit(1)
                        Spacer(minLength: 2)
                        historyActions(entry, compact: compact, p)
                    }.padding(.leading, 22).padding(.trailing, 12).padding(.top, 16)
                    SlimScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if view != "target" {
                                historyText("原文", text: entry.Source, color: p.muted, badge: nil, p)
                            }
                            if view != "source" {
                                ForEach(Array(entry.Results.enumerated()), id: \.offset) { _, result in
                                    historyText(result.ServiceName, text: result.Error ?? result.Text,
                                                color: result.Error == nil ? p.text : p.danger,
                                                badge: Palette.badge(result.ServiceName), p)
                                }
                            }
                        }.padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 22)
                    }.scrollContentBackground(.hidden)
                }
            } else {
                Text(app.history.isEmpty ? "暂无记录" : "暂无收藏").foregroundStyle(p.faint).font(.ht(13))
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).card(p, radius: 12)
    }

    private func historyActions(_ entry: HistoryEntry, compact: Bool, _ p: Palette) -> some View {
        let viewLabel = view == "source" ? "原" : view == "target" ? "译" : "双"
        let viewTip = view == "source" ? "仅原文 · 点击只看译文" : view == "target" ? "仅译文 · 点击显示双语" : "双语 · 点击只看原文"
        let copyLabel = view == "source" ? "复制原文" : "复制译文"
        return Group {
            IconButton(icon: viewLabel, tip: viewTip, active: view != "both", literal: true) {
                app.changeSettings { $0.HistoryView = view == "both" ? "source" : view == "source" ? "target" : "both" }
            }
            IconButton(icon: "M", tip: "Markdown 渲染", active: app.settings.MarkdownResults, literal: true) {
                app.changeSettings { $0.MarkdownResults.toggle() }
            }
            IconButton(icon: entry.Favorite ? "star.fill" : "star", tip: entry.Favorite ? "取消收藏" : "收藏",
                       tint: entry.Favorite ? p.star : nil) {
                app.editHistory {
                    if let index = $0.firstIndex(where: { $0.id == entry.id }) { $0[index].Favorite.toggle() }
                }
            }
            TextButton(title: compact ? "" : "使用原文", icon: "arrow.clockwise", height: 30) {
                if !app.busy { app.reuse(entry.Source); close() }
            }.disabled(app.busy).help(app.busy ? "当前任务完成后可用" : "使用原文")
                .accessibilityLabel("使用原文")
            TextButton(title: compact ? "" : copyLabel, icon: "doc.on.doc", height: 30) {
                let value = view == "source" ? entry.Source : entry.Results.filter { $0.Error == nil }.map(\.Text).joined(separator: "\n\n")
                copyText(value)
            }.help(copyLabel).accessibilityLabel(copyLabel)
            IconButton(icon: "trash", tip: "删除") {
                deleteID = entry.id
                confirmDelete = true
            }
        }
    }

    private func historyText(_ title: String, text: String, color: Color, badge: Color?, _ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                if let badge { Circle().fill(badge).frame(width: 8, height: 8) }
                Text(title).font(.ht(13, heading: true)).foregroundStyle(p.muted)
            }
            Group {
                if app.settings.MarkdownResults { MarkdownContent(text: text) }
                else { Text(text).font(.ht(15)).lineSpacing(2).textSelection(.enabled) }
            }.foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func date(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
