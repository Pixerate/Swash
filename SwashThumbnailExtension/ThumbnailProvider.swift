//
//  ThumbnailProvider.swift
//  SwashThumbnailExtension
//

import QuickLookThumbnailing
import AppKit

/// Nonisolated: Quick Look calls the drawing block on a background queue, and the target's
/// default MainActor isolation would otherwise trap there (GOTCHAS #32).
nonisolated class ThumbnailProvider: QLThumbnailProvider {

    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        // Only the start of the page is drawn, so read just the start of the file. A character cut
        // at the end of the 4 KB lies past what's drawn.
        let head = (try? FileHandle(forReadingFrom: request.fileURL)).flatMap { handle -> Data? in
            defer { try? handle.close() }
            return try? handle.read(upToCount: 4096)
        } ?? Data()
        let text = String(decoding: head, as: UTF8.self)
        let pageSize = MarkdownThumbnail.pageSize(fitting: request.maximumSize)
        let reply = QLThumbnailReply(contextSize: pageSize) { context -> Bool in
            MarkdownThumbnail.draw(text, in: context, size: pageSize)
            return true
        }
        handler(reply, nil)
    }
}

/// A Markdown file's thumbnail: a white page in Letter proportions with the start of the document,
/// its headings bold and larger and its Markdown marks left out, like Finder's own document pages.
nonisolated enum MarkdownThumbnail {
    /// Letter proportions (8.5 × 11), as large as fits in `maximum`.
    static func pageSize(fitting maximum: CGSize) -> CGSize {
        let aspect: CGFloat = 8.5 / 11
        let width = min(maximum.width, maximum.height * aspect)
        return CGSize(width: max(1, width.rounded()), height: max(1, (width / aspect).rounded()))
    }

    static func draw(_ text: String, in context: CGContext, size: CGSize) {
        // Quick Look's bitmap is `size` times the screen scale in pixels, with no scale applied
        // to the context, so drawing in points filled only its bottom-left corner (GOTCHAS #203).
        // Scale to the bitmap's pixels unless the context is already scaled.
        let pixels = CGFloat(context.width) / size.width
        let applied = abs(context.ctm.a)
        if pixels > 0, applied > 0, abs(pixels - applied) > 0.01 {
            context.scaleBy(x: pixels / applied, y: pixels / applied)
        }

        let bounds = CGRect(origin: .zero, size: size)
        // A page is white whatever the appearance, as Finder draws text documents
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)

        NSGraphicsContext.saveGraphicsState()
        // Flip, so lines are laid out from the top
        context.saveGState()
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)

        let margin = size.width * 0.1
        let textRect = bounds.insetBy(dx: margin, dy: margin)
        page(for: text, width: size.width).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The page's text: Markdown lines as styled paragraphs, with the marks left out.
    static func page(for text: String, width: CGFloat) -> NSAttributedString {
        let body = max(3, width * 0.045)
        let ink = NSColor(white: 0.12, alpha: 1)
        let muted = NSColor(white: 0.4, alpha: 1)
        let result = NSMutableAttributedString()
        var inFence = false
        var inFrontMatter = false
        for (index, raw) in text.components(separatedBy: .newlines).prefix(60).enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if index == 0 && line == "---" { inFrontMatter = true; continue }
            if inFrontMatter { if line == "---" || line == "..." { inFrontMatter = false }; continue }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            var font = NSFont.systemFont(ofSize: body)
            var color = ink
            var spacingBefore = body * 0.35
            if inFence {
                font = .monospacedSystemFont(ofSize: body * 0.9, weight: .regular)
                color = muted
                spacingBefore = 0
            } else if let match = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                let level = line[match].filter { $0 == "#" }.count
                let scale: CGFloat = level == 1 ? 1.6 : level == 2 ? 1.3 : 1.1
                font = .systemFont(ofSize: body * scale, weight: .bold)
                spacingBefore = body * 0.6
                line = String(line[match.upperBound...])
            } else if line.range(of: #"^([-*_]\s*){3,}$"#, options: .regularExpression) != nil {
                continue
            } else if line.hasPrefix("|") {
                line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && $0.range(of: #"^:?-+:?$"#, options: .regularExpression) == nil }
                    .joined(separator: "   ")
                if line.isEmpty { continue }
                spacingBefore = 0
            } else if let match = line.range(of: #"^[-*+]\s+(\[[ xX]\]\s+)?"#, options: .regularExpression) {
                let box = line[match].contains("[") ? (line[match].lowercased().contains("[x]") ? "☑ " : "☐ ") : "• "
                line = box + line[match.upperBound...]
                spacingBefore = 0
            } else if line.hasPrefix(">") {
                line = String(line.drop(while: { $0 == ">" || $0 == " " }))
                color = muted
            }
            if !inFence {
                line = line.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
                line = line.replacingOccurrences(of: #"(\*\*|__|\*|_(?=\S)|`|~~)"#, with: "", options: .regularExpression)
            }
            if line.isEmpty {
                continue
            }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            style.paragraphSpacingBefore = result.length == 0 ? 0 : spacingBefore
            style.lineSpacing = body * 0.15
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(NSAttributedString(string: line, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: style,
            ]))
        }
        return result
    }
}
