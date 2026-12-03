import SwiftUI

struct MarkdownContent: View {
    @Environment(\.colorScheme) private var scheme
    let text: String

    enum Block: Equatable {
        case line(String)
        case heading(Int, String)
        case list(String, String, Int)
        case quote(String)
        case code(String)
        case table([[String]], [AlignmentHint])
        case rule
        case space
    }

    enum AlignmentHint: Equatable {
        case leading, center, trailing
        var alignment: Alignment {
            switch self { case .leading: .leading; case .center: .center; case .trailing: .trailing }
        }
    }

    var body: some View {
        let p = Palette(scheme)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case let .line(line): inline(line)
                case let .heading(level, heading):
                    inline(heading).font(.system(size: 15 * ([1: 1.45, 2: 1.3, 3: 1.15][level] ?? 1), weight: .semibold))
                        .padding(.bottom, 3)
                case let .list(marker, line, depth):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(marker).foregroundStyle(p.muted)
                        inline(line)
                    }.padding(.leading, 5 + CGFloat(depth) * 7)
                case let .quote(line):
                    HStack(alignment: .top, spacing: 9) {
                        Rectangle().fill(p.accent.opacity(0.6)).frame(width: 3).accessibilityHidden(true)
                        inline(line).foregroundStyle(p.muted)
                    }.fixedSize(horizontal: false, vertical: true)
                case let .code(code):
                    SlimScrollView(.horizontal) {
                        Text(code).font(.system(size: 13, design: .monospaced))
                            .textSelection(.enabled).fixedSize().padding(9)
                    }.background(p.alt, in: RoundedRectangle(cornerRadius: 6))
                case let .table(rows, alignments):
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { row, cells in
                            GridRow {
                                ForEach(0..<alignments.count, id: \.self) { column in
                                    inline(column < cells.count ? cells[column] : "")
                                        .fontWeight(row == 0 ? .semibold : .regular)
                                        .padding(.vertical, 5).padding(.horizontal, 8)
                                        .frame(maxWidth: .infinity, alignment: alignments[column].alignment)
                                        .background(row == 0 ? p.alt : p.surface)
                                        .overlay { Rectangle().strokeBorder(p.stroke, lineWidth: 0.5) }
                                }
                            }
                        }
                    }.padding(.vertical, 3)
                case .rule: Rectangle().fill(p.stroke).frame(height: 1).padding(.vertical, 4)
                case .space: Color.clear.frame(height: 6)
                }
            }
        }
        .font(.ht(15))
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func inline(_ text: String) -> Text {
        var value = Self.attributes(text)
        for run in Array(value.runs) {
            guard let intent = run.inlinePresentationIntent else { continue }
            if intent.contains(.code) {
                value[run.range].font = .system(size: 14, design: .monospaced)
                value[run.range].backgroundColor = Palette(scheme).alt
            } else if intent.contains(.emphasized) {
                var shear = CGAffineTransform(a: 1, b: 0, c: 0.22, d: 1, tx: 0, ty: 0)
                let face = intent.contains(.stronglyEmphasized) ? "PingFangSC-Semibold" : "PingFangSC-Regular"
                value[run.range].font = Font(CTFontCreateWithName(face as CFString, 15, &shear))
            }
        }
        return Text(value)
    }

    private static let emphasisBoundary = "\u{2002}\u{2063}"
    private static let cjkEmphasis = try! NSRegularExpression(
        pattern: #"(?<![\\*])(\*{1,3})(?=\S)([^*\n]+?\p{P})\1(?=[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}])"#
    )

    static func attributes(_ text: String) -> AttributedString {
        // CommonMark needs a word boundary after a closing delimiter preceded
        // by punctuation. Insert one for CJK, then remove it from the output.
        let normalized = cjkEmphasis.stringByReplacingMatches(in: text,
            range: NSRange(text.startIndex..., in: text), withTemplate: "$0" + emphasisBoundary)
        var rendered = (try? AttributedString(markdown: normalized,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        while let boundary = rendered.range(of: emphasisBoundary) { rendered.removeSubrange(boundary) }
        let unsafe = rendered.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let url = run.link, !["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return run.range
        }
        for range in unsafe { rendered[range].link = nil }
        return rendered
    }

    static func plainText(_ text: String) -> String {
        blocks(text).map { block in
            switch block {
            case let .line(value), let .heading(_, value), let .list(_, value, _), let .quote(value):
                String(attributes(value).characters)
            case let .code(code): code
            case let .table(rows, _): rows.map { $0.map { String(attributes($0).characters) }.joined(separator: "，") }.joined(separator: "\n")
            case .space, .rule: ""
            }
        }.joined(separator: "\n")
    }

    static func blocks(_ text: String) -> [Block] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [Block] = []
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let line = raw.trimmed
            index += 1
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                // A closing fence is at least as long as the opening one and has no info string.
                let marker = line.first!
                let width = line.prefix { $0 == marker }.count
                func closes(_ candidate: String) -> Bool {
                    // CommonMark: at most three spaces of indent; four make it code.
                    guard candidate.prefix(while: { $0 == " " }).count <= 3 else { return false }
                    let text = candidate.trimmed
                    return text.count >= width && text.allSatisfy { $0 == marker }
                }
                var code: [String] = []
                while index < lines.count && !closes(lines[index]) {
                    code.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                result.append(.code(code.joined(separator: "\n")))
            } else if line.contains("|"), index < lines.count, let alignments = divider(lines[index]) {
                let header = cells(line)
                if header.count != alignments.count { result.append(.line(raw)); continue }
                var rows = [header]
                index += 1
                while index < lines.count && lines[index].contains("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                result.append(.table(rows, alignments))
            } else if line.isEmpty {
                result.append(.space)
            } else if line == "---" || line == "***" || line == "___" {
                result.append(.rule)
            } else if let boundary = line.firstIndex(of: " "), (1...6).contains(line.distance(from: line.startIndex, to: boundary)),
                      line[..<boundary].allSatisfy({ $0 == "#" }) {
                result.append(.heading(line.distance(from: line.startIndex, to: boundary), String(line[line.index(after: boundary)...])))
            } else if line.hasPrefix(">") {
                result.append(.quote(String(line.dropFirst()).trimmed))
            } else if let boundary = line.firstIndex(of: " ") {
                let marker = String(line[..<boundary])
                let numeric = marker.last == "." && !marker.dropLast().isEmpty && marker.dropLast().allSatisfy(\.isNumber)
                if numeric || ["-", "+", "*"].contains(marker) {
                    result.append(.list(numeric ? marker : "•", String(line[line.index(after: boundary)...]),
                                        raw.prefix(while: { $0 == " " || $0 == "\t" }).count))
                } else { result.append(.line(raw)) }
            } else {
                result.append(.line(raw))
            }
        }
        return result
    }

    private static func cells(_ row: String) -> [String] {
        var line = row.trimmed
        if line.first == "|" { line.removeFirst() }
        if line.last == "|", !line.hasSuffix("\\|") { line.removeLast() }
        return line.replacingOccurrences(of: "\\|", with: "\u{E000}")
            .components(separatedBy: "|").map { $0.replacingOccurrences(of: "\u{E000}", with: "|").trimmed }
    }

    private static func divider(_ row: String) -> [AlignmentHint]? {
        guard row.contains("|") else { return nil }
        let parts = cells(row)
        guard parts.allSatisfy({ $0.contains("-") && $0.allSatisfy { $0 == "-" || $0 == ":" } }) else { return nil }
        return parts.map {
            if $0.hasPrefix(":") && $0.hasSuffix(":") { return .center }
            if $0.hasSuffix(":") { return .trailing }
            return .leading
        }
    }
}
