//
//  PreviewViewController.swift
//  SwashQuickLookExtension
//
//  Created by Jack James on 01/08/2026.
//

import Cocoa
import Quartz
import QuickLookUI
import SwiftUI

class PreviewViewController: NSViewController, QLPreviewingController {

    /// Quick Look shows at most this much of a file, so pressing Space on a huge file stays instant.
    static let maximumPreviewBytes = 256 * 1024

    /// The typography to show with; nil reads Settings › Appearance from the App Group
    /// (`SharedTypography`), falling back to the defaults. The parity suite sets it.
    var typography: EditorTypography?

    override func loadView() {
        self.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    /// The editor showing the file, kept so it lives as long as the preview.
    private(set) var editorController: SwashEditorController?

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        // Quick Look shows the file as reading does: the read-only editor, styled by
        // `MarkdownEditorStyler` (reading and writing plan, PR 11). It can't enter writing
        // (`canWrite: false`), so a click or a key selects rather than edits. The file is read off
        // the main thread; the editor is built and styled on it. Math and Mermaid show as source:
        // the extension doesn't bundle the WebKit renderer (`RichContentRenderer.isAvailable`).
        let typography = self.typography ?? SharedTypography.forQuickLook
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let content = try Self.previewText(of: url)
                DispatchQueue.main.async {
                    self.showEditor(content: content, baseURL: url.deletingLastPathComponent(), typography: typography)
                    handler(nil)
                }
            } catch {
                handler(error)
            }
        }
    }

    private func showEditor(content: String, baseURL: URL, typography: EditorTypography) {
        let controller = SwashEditorController()
        controller.activity = DocumentActivityModel(canWrite: false, startingIn: .reading)
        editorController = controller
        // Read-only: nothing is written back (bindings that ignore what they're given)
        let editor = SwashTextView(text: Binding(get: { content }, set: { _ in }),
                                   selectedRange: Binding(get: { nil }, set: { _ in }),
                                   selectionRect: Binding(get: { nil }, set: { _ in }),
                                   isStyled: true, flavor: .github, baseURL: baseURL, controller: controller,
                                   typography: typography)
        let hostingController = NSHostingController(rootView: editor)
        addChild(hostingController)
        hostingController.view.frame = view.bounds
        hostingController.view.autoresizingMask = [.width, .height]
        view.addSubview(hostingController.view)
    }

    /// The start of the file as text, cut at a line break when it is longer than the limit, with a
    /// note saying how much is shown.
    static func previewText(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = try handle.read(upToCount: maximumPreviewBytes + 1) ?? Data()
        let truncated = data.count > maximumPreviewBytes
        if truncated {
            data = data.prefix(maximumPreviewBytes)
            if let lastNewline = data.lastIndex(of: 0x0A) {
                data = data.prefix(upTo: lastNewline)
            }
        }
        var content: String
        if let utf8String = String(data: data, encoding: .utf8) {
            content = utf8String
        } else if let latin1String = String(data: data, encoding: .isoLatin1) {
            content = latin1String
        } else {
            content = String(decoding: data, as: UTF8.self)
        }
        if truncated {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            let total = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            let shown = ByteCountFormatter.string(fromByteCount: Int64(maximumPreviewBytes), countStyle: .file)
            content += "\n\n---\n\n*Preview shows the first \(shown) of \(total). Open the file in Swash to see all of it.*\n"
        }
        return content
    }
}
