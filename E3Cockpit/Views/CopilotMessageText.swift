import SwiftUI

/// The small slice of Markdown a chat reply uses: paragraphs, lists and inline emphasis.
enum CopilotMarkdown {
    enum Block: Equatable {
        case paragraph(String)
        case item(marker: String, text: String)
    }

    static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if let bullet = ["* ", "- ", "• "].first(where: line.hasPrefix) {
                flush()
                blocks.append(.item(marker: "•", text: String(line.dropFirst(bullet.count))))
            } else if let number = line.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) {
                flush()
                blocks.append(.item(marker: String(line[number]).trimmingCharacters(in: .whitespaces),
                                    text: String(line[number.upperBound...])))
            } else if let heading = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
                flush()
                blocks.append(.paragraph("**" + line[heading.upperBound...] + "**"))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

struct CopilotMessageText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.sm) {
            ForEach(Array(CopilotMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let line):
                    Text(CopilotMarkdown.inline(line))
                case .item(let marker, let line):
                    HStack(alignment: .firstTextBaseline, spacing: DesignSystem.Spacing.sm) {
                        Text(marker).foregroundStyle(DesignSystem.Palette.textSecondary)
                        Text(CopilotMarkdown.inline(line))
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
