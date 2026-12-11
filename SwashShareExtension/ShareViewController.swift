//
//  ShareViewController.swift
//  SwashShareExtension
//

#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PixerateMarkdown

/// What the sheet shows. The sheet's view is built once, in `loadView`: the Share menu embeds that
/// view, so content that arrives later must update it in place, not replace `view`.
@Observable
final class ShareSheetModel {
    var text = ""
    var title = ""
    /// False until the shared content has been read, so the sheet can show that it's loading.
    var isLoaded = false
}

class ShareViewController: NSViewController {

    private let model = ShareSheetModel()

    override func loadView() {
        let hostingView = NSHostingView(rootView: ShareView(
            model: model,
            onCancel: { [weak self] in
                self?.cancel()
            },
            onPost: { [weak self] title, text in
                self?.post(title: title, text: text)
            }
        ))
        hostingView.frame = NSRect(x: 0, y: 0, width: 450, height: 320)
        self.view = hostingView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        extractSharedContent()
    }

    private func cancel() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
        extensionContext?.cancelRequest(withError: error)
    }

    private func post(title: String, text: String) {
        if let encodedText = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let encodedTitle = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "swash://new?text=\(encodedText)&title=\(encodedTitle)") {
            NSWorkspace.shared.open(url)
        }
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    private func extractSharedContent() {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        Task { [weak self] in
            let (text, title) = await ShareContentExtractor.extract(from: items)
            await MainActor.run {
                guard let model = self?.model else { return }
                model.text = text
                model.title = ShareContentExtractor.suggestedTitle(pageTitle: title, text: text) ?? ""
                model.isLoaded = true
            }
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareSheetModel
    var onCancel: () -> Void
    var onPost: (String, String) -> Void

    /// Swash's own icon: the extension's bundle sits in Swash.app/Contents/PlugIns.
    private static let appIcon: NSImage = {
        let appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return NSWorkspace.shared.icon(forFile: appURL.path)
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(nsImage: Self.appIcon)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                Text("Save to Swash")
                    .font(.headline)
                Spacer()
                if !model.isLoaded {
                    ProgressView().controlSize(.small)
                }
            }

            TextField("Title", text: $model.title, prompt: Text("Untitled"))
                .textFieldStyle(.roundedBorder)

            TextEditor(text: $model.text)
                .font(.body)
                .padding(4)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(6)

            HStack {
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Create Note in Swash") {
                    onPost(model.title, model.text)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 450, height: 320)
    }
}

#Preview("Loaded") {
    @Previewable @State var model: ShareSheetModel = {
        let model = ShareSheetModel()
        model.text = "Pack the tent, the stove and the maps."
        model.title = "Pack the tent, the stove and the maps"
        model.isLoaded = true
        return model
    }()
    ShareView(model: model, onCancel: {}, onPost: { _, _ in })
}

#Preview("Loading") {
    @Previewable @State var model = ShareSheetModel()
    ShareView(model: model, onCancel: {}, onPost: { _, _ in })
}
#else
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PixerateMarkdown

/// iOS share extension. Extensions can't open the app, so the note is saved to the App Group
/// inbox; Swash moves it into its documents and opens it when it next comes to the front.
class ShareViewController: UIViewController {
    /// Must match `DocumentOpener.appGroupIdentifier` in the app.
    private static let appGroupIdentifier = "group.com.pixerate.Swash.shared"

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { [weak self] in
            guard let self = self else { return }
            let items = self.extensionContext?.inputItems as? [NSExtensionItem] ?? []
            let (text, title) = await ShareContentExtractor.extract(from: items)
            let host = UIHostingController(rootView: ShareNoteView(
                text: text,
                initialTitle: ShareContentExtractor.suggestedTitle(pageTitle: title, text: text) ?? "Shared Note",
                onCancel: { [weak self] in self?.cancel() },
                onSave: { [weak self] title, text in self?.save(title: title, text: text) ?? "Swash isn't available." }))
            self.addChild(host)
            host.view.frame = self.view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.view.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    private func cancel() {
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    /// Saves the note to the inbox and closes the sheet; returns an error message on failure.
    private func save(title: String, text: String) -> String? {
        guard let inbox = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)?
            .appendingPathComponent("Inbox", isDirectory: true) else {
            return "Swash can't receive notes from this build (its App Group isn't set up)."
        }
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let base = title.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
            var file = inbox.appendingPathComponent(base.isEmpty ? "Shared Note" : base).appendingPathExtension("md")
            var counter = 2
            while FileManager.default.fileExists(atPath: file.path) {
                file = inbox.appendingPathComponent("\(base.isEmpty ? "Shared Note" : base) \(counter)").appendingPathExtension("md")
                counter += 1
            }
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        return nil
    }
}

struct ShareNoteView: View {
    @State private var title: String
    @State private var text: String
    @State private var errorMessage: String?
    var onCancel: () -> Void
    var onSave: (String, String) -> String?

    init(text: String, initialTitle: String = "Shared Note", onCancel: @escaping () -> Void, onSave: @escaping (String, String) -> String?) {
        _text = State(initialValue: text)
        _title = State(initialValue: initialTitle)
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") {
                    TextField("Title", text: $title)
                }
                Section("Markdown") {
                    TextEditor(text: $text)
                        .font(.body)
                        .frame(minHeight: 180)
                }
                if let errorMessage = errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Save to Swash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { errorMessage = onSave(title, text) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
#endif
