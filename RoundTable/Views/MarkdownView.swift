import AppKit
import SwiftUI

/// Renders the Markdown that Claude and Codex reply in: headings, bullet/numbered/nested lists, tables,
/// code blocks, quotes and rules, plus inline bold/italic/code/links. File links like
/// [routes.ts](/abs/path/routes.ts:42) open the file.
struct MarkdownView: View {
    var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            MarkdownLinks.open(url) ? .handled : .systemAction
        })
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            MarkdownInline.text(text)
                .font(level <= 1 ? .title3.weight(.semibold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, 4)
        case .paragraph(let text):
            MarkdownInline.text(text).lineSpacing(3)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 14, alignment: .trailing)
                        MarkdownInline.text(item.text).lineSpacing(2)
                    }
                    .padding(.leading, CGFloat(item.level) * 18)
                }
            }
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 8))
        case .table(let header, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { index, cell in
                            MarkdownInline.text(cell).fontWeight(.semibold)
                                .frame(width: Self.columnWidth(index, header: header, rows: rows), alignment: .leading)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { index, cell in
                                // Wrap long cells instead of cutting them off.
                                MarkdownInline.text(cell)
                                    .frame(width: Self.columnWidth(index, header: header, rows: rows), alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .background(Color.secondary.opacity(0.07), in: .rect(cornerRadius: 8))
        case .quote(let text):
            HStack(spacing: 10) {
                Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 3)
                MarkdownInline.text(text).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider()
        case .image(let path, let alt):
            ImageThumbnail(path: path, caption: alt)
        }
    }
}

extension MarkdownView {
    /// A column is as wide as its longest cell needs, up to 300 pt; longer text wraps.
    static func columnWidth(_ index: Int, header: [String], rows: [[String]]) -> CGFloat {
        let longest = ([header] + rows).compactMap { $0.indices.contains(index) ? $0[index].count : nil }.max() ?? 0
        return min(300, max(60, CGFloat(longest) * 7.5))
    }
}

enum MarkdownInline {
    /// Bold, italic, `code`, links and ~~strikethrough~~. File-path links show just their name.
    static func text(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var attributed = try? AttributedString(markdown: source, options: options) else { return Text(source) }
        for run in attributed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            attributed[run.range].font = .system(.body, design: .monospaced).weight(.medium)
            attributed[run.range].backgroundColor = Color.secondary.opacity(0.12)
        }
        return Text(attributed)
    }
}

enum MarkdownLinks {
    /// Opens file links (absolute paths, optionally ending in :line) in the default app. Returns false for web links.
    @discardableResult
    static func open(_ url: URL) -> Bool {
        let raw = url.scheme == "file" ? url.path : (url.scheme == nil ? url.absoluteString.removingPercentEncoding ?? url.absoluteString : "")
        guard raw.hasPrefix("/") || raw.hasPrefix("~") else { return false }
        let path = (raw.replacingOccurrences(of: #":\d+(:\d+)?$"#, with: "", options: .regularExpression) as NSString)
            .expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { return false }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
        return true
    }
}

enum MarkdownBlock {
    struct ListItem { var level: Int; var marker: String; var text: String }

    case heading(Int, String)
    case paragraph(String)
    case list([ListItem])
    case code(String)
    case table([String], [[String]])
    case quote(String)
    case rule
    case image(String, String)   // path, alt

    static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var list: [ListItem] = []
        var i = 0

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph.removeAll()
        }
        func flushList() {
            if !list.isEmpty { blocks.append(.list(list)) }
            list.removeAll()
        }
        func flushAll() { flushParagraph(); flushList() }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Code block.
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushAll()
                let fence = String(trimmed.prefix(3))
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[i]); i += 1
                }
                blocks.append(.code(code.joined(separator: "\n")))
                i += 1
                continue
            }
            // Table: a | row followed by a |---| separator.
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushAll()
                let header = cells(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    var row = cells(lines[i])
                    if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
                    rows.append(Array(row.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header, rows))
                continue
            }
            if trimmed.isEmpty { flushAll(); i += 1; continue }
            // Images: ![alt](path) on a line (possibly several), shown as pictures.
            let images = trimmed.matches(of: /!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)/)
            if !images.isEmpty, images.allSatisfy({ ImagePaths.normalize(String($0.2)).hasPrefix("/") }) {
                let rest = trimmed.replacing(/!\[[^\]]*\]\([^)]*\)/, with: "").trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { flushList(); paragraph.append(rest) }
                flushAll()
                for m in images { blocks.append(.image(String(m.2), String(m.1))) }
                i += 1
                continue
            }
            // Heading.
            if let m = trimmed.firstMatch(of: /^(#{1,6})\s+(.*)$/) {
                flushAll()
                blocks.append(.heading(m.1.count, String(m.2).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
                i += 1
                continue
            }
            // Horizontal rule.
            if trimmed.firstMatch(of: /^(-{3,}|\*{3,}|_{3,})$/) != nil { flushAll(); blocks.append(.rule); i += 1; continue }
            // Quote (consecutive > lines).
            if trimmed.hasPrefix(">") {
                flushAll()
                var quoted: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quoted.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quoted.joined(separator: "\n")))
                continue
            }
            // List item: bullet, number or task box, nested by indentation.
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            if let m = trimmed.firstMatch(of: /^([-*+]|\d{1,3}[.)])\s+(.*)$/) {
                flushParagraph()
                var body = String(m.2)
                var marker = m.1.first.map { "-*+".contains($0) } == true ? "•" : String(m.1)
                if let task = body.firstMatch(of: /^\[([ xX])\]\s+(.*)$/) {
                    marker = task.1 == " " ? "☐" : "☑"
                    body = String(task.2)
                }
                list.append(ListItem(level: min(indent / 2, 4), marker: marker, text: body))
                i += 1
                continue
            }
            // A continuation line of a list item.
            if !list.isEmpty, indent >= 2 {
                list[list.count - 1].text += " " + trimmed
                i += 1
                continue
            }
            flushList()
            paragraph.append(line)
            i += 1
        }
        flushAll()
        return blocks
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).firstMatch(of: /^\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?$/) != nil
    }

    private static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
