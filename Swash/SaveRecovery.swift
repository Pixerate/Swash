//
//  SaveRecovery.swift
//  Swash
//
//  Actionable recovery when saving a note fails: "Save As..." export, 1-click local
//  emergency rescue copies, macOS NSDocument error recovery hooks, and the persistent
//  SaveFailureBanner across macOS and iOS.
//

import SwiftUI
import UniformTypeIdentifiers
import OSLog
#if os(macOS)
import AppKit
import ObjectiveC.runtime
import MacAppKitExtras
#elseif os(iOS)
import UIKit
#endif

private let saveRecoveryLogger = Logger(subsystem: "com.pixerate.Swash", category: "SaveRecovery")

struct SaveFailure: Identifiable, Equatable {
    let id = UUID()
    let fileURL: URL?
    let title: String
    let errorDescription: String
    let isPermissionError: Bool
    let isOutOfSpaceError: Bool

    static func from(error: Error, fileURL: URL?, title: String) -> SaveFailure {
        let nsError = error as NSError
        return SaveFailure(
            fileURL: fileURL,
            title: title,
            errorDescription: nsError.localizedDescription,
            isPermissionError: hasPermissionError(nsError),
            isOutOfSpaceError: hasOutOfSpaceError(nsError)
        )
    }

    static func isUserCancelled(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isUserCancelled(underlying)
        }
        return false
    }

    static func isSaveWriteError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileWriteUnknownError,
                 NSFileWriteNoPermissionError,
                 NSFileWriteInvalidFileNameError,
                 NSFileWriteFileExistsError,
                 NSFileWriteInapplicableStringEncodingError,
                 NSFileWriteUnsupportedSchemeError,
                 NSFileWriteOutOfSpaceError,
                 NSFileWriteVolumeReadOnlyError:
                return true
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EACCES, EPERM, EROFS, ENOSPC, EDQUOT, EIO:
                return true
            default:
                break
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isSaveWriteError(underlying)
        }
        return false
    }

    private static func hasPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EACCES) || error.code == Int(EPERM)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return hasPermissionError(underlying)
        }
        return false
    }

    private static func hasOutOfSpaceError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(ENOSPC) || error.code == Int(EDQUOT)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return hasOutOfSpaceError(underlying)
        }
        return false
    }
}

@MainActor
enum DocumentSaveRecovery {
    static let macRecoveryFolderName = "Swash Recovered Notes"

    /// Writes a collision-free UTF-8 Markdown rescue copy to a sandbox-writable local location.
    /// On macOS this writes to `temporaryDirectory/Swash Recovered Notes/` and optionally reveals in Finder.
    /// On iOS this creates a note in `On My iPhone/iPad > Swash` (falling back to `temporaryDirectory`).
    @discardableResult
    static func writeEmergencyCopy(
        text: String,
        title: String,
        pathExtension: String = "md",
        revealInFinder: Bool = true
    ) throws -> URL {
        let baseName = normalizedBaseName(from: title)
        let ext = pathExtension.isEmpty ? "md" : pathExtension

        #if os(macOS)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(macRecoveryFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let targetURL = DocumentConflicts.uniqueURL(in: folder, name: baseName, extension: ext)
        try text.write(to: targetURL, atomically: true, encoding: .utf8)
        if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
        }
        saveRecoveryLogger.info("Wrote emergency rescue copy to \(targetURL.lastPathComponent, privacy: .public)")
        return targetURL
        #elseif os(iOS)
        do {
            let url = try DocumentOpener.createDocument(title: baseName, text: text, opensForWriting: false)
            saveRecoveryLogger.info("Wrote emergency rescue copy to Documents: \(url.lastPathComponent, privacy: .public)")
            return url
        } catch {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(macRecoveryFolderName, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let targetURL = DocumentConflicts.uniqueURL(in: folder, name: baseName, extension: ext)
            try text.write(to: targetURL, atomically: true, encoding: .utf8)
            saveRecoveryLogger.info("Wrote emergency rescue copy to temp: \(targetURL.lastPathComponent, privacy: .public)")
            return targetURL
        }
        #endif
    }

    static func normalizedBaseName(from title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutExt: String
        if let dot = trimmed.lastIndex(of: "."), dot > trimmed.startIndex {
            let ext = String(trimmed[trimmed.index(after: dot)...]).lowercased()
            if ["md", "markdown", "mdown", "mkdn", "mkd", "mdwn", "mdtext", "mdtxt", "rmd", "txt"].contains(ext) {
                withoutExt = String(trimmed[..<dot])
            } else {
                withoutExt = trimmed
            }
        } else {
            withoutExt = trimmed
        }
        return MarkdownTitleSuggestion.cleanFileName(withoutExt)
    }

    static func isDirectoryWritable(_ directoryURL: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        return FileManager.default.isWritableFile(atPath: directoryURL.path)
    }
}

// MARK: - macOS Save As Panel & NSDocument Error Hook

#if os(macOS)
extension DocumentSaveRecovery {
    fileprivate final class WindowRegistration {
        weak var window: NSWindow?
        weak var document: NSDocument?
        var textProvider: () -> String
        var onSaveFailure: (SaveFailure?) -> Void

        init(window: NSWindow, document: NSDocument?, textProvider: @escaping () -> String, onSaveFailure: @escaping (SaveFailure?) -> Void) {
            self.window = window
            self.document = document
            self.textProvider = textProvider
            self.onSaveFailure = onSaveFailure
        }
    }

    private static var registrations: [WindowRegistration] = []
    private static var swizzled = false

    static func registerWindow(
        _ window: NSWindow,
        textProvider: @escaping () -> String,
        onSaveFailure: @escaping (SaveFailure?) -> Void
    ) {
        pruneRegistrations()
        let doc = NSDocumentController.shared.document(for: window)
        if let existing = registrations.first(where: { $0.window === window }) {
            existing.document = doc
            existing.textProvider = textProvider
            existing.onSaveFailure = onSaveFailure
        } else {
            registrations.append(WindowRegistration(
                window: window,
                document: doc,
                textProvider: textProvider,
                onSaveFailure: onSaveFailure
            ))
        }
    }

    static func unregisterWindow(_ window: NSWindow) {
        registrations.removeAll { $0.window == nil || $0.window === window }
    }

    private static func pruneRegistrations() {
        registrations.removeAll { $0.window == nil }
    }

    fileprivate static func registration(for document: NSDocument) -> WindowRegistration? {
        pruneRegistrations()
        if let match = registrations.first(where: { $0.document === document }) {
            return match
        }
        let docWindows = document.windowControllers.compactMap(\.window)
        if let match = registrations.first(where: { reg in
            guard let win = reg.window else { return false }
            return docWindows.contains(where: { $0 === win })
        }) {
            match.document = document
            return match
        }
        return nil
    }

    static func safeDirectoryURL(for originalURL: URL?) -> URL? {
        if let parent = originalURL?.deletingLastPathComponent(), isDirectoryWritable(parent) {
            return parent
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    /// Presents an NSSavePanel to rescue or Save As the edited text, redirecting away from
    /// non-writable or unreachable parent directories.
    static func runSaveAsPanel(
        text: String,
        title: String,
        originalURL: URL?,
        window: NSWindow?,
        completion: @escaping (Result<URL, Error>?) -> Void
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.markdown, .plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let ext = originalURL?.pathExtension
        let resolvedExt = (ext?.isEmpty == false) ? ext! : "md"
        panel.nameFieldStringValue = "\(normalizedBaseName(from: title)).\(resolvedExt)"
        panel.directoryURL = safeDirectoryURL(for: originalURL)

        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let targetURL = panel.url else {
                completion(nil)
                return
            }
            do {
                try text.write(to: targetURL, atomically: true, encoding: .utf8)
                completion(.success(targetURL))
            } catch {
                completion(.failure(error))
            }
        }

        if let window {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(panel.runModal())
        }
    }

    /// Installs swizzling on `NSDocument.save(to:ofType:for:completionHandler:)` and
    /// `NSDocument.willPresentError(_:)` so standalone `DocumentGroup` save failures offer
    /// "Save As..." and "Save Rescue Copy" and update the window's SaveFailureBanner.
    static func installMacSaveErrorHook() {
        guard !swizzled else { return }
        swizzled = true

        let docClass = NSDocument.self
        if let original = class_getInstanceMethod(docClass, #selector(NSDocument.save(to:ofType:for:completionHandler:))),
           let replacement = class_getInstanceMethod(docClass, #selector(NSDocument.swash_save(to:ofType:for:completionHandler:))) {
            method_exchangeImplementations(original, replacement)
        }
        if let original = class_getInstanceMethod(docClass, #selector(NSDocument.willPresentError(_:))),
           let replacement = class_getInstanceMethod(docClass, #selector(NSDocument.swash_willPresentError(_:))) {
            method_exchangeImplementations(original, replacement)
        }
    }

    /// Enriches `error` with "Save As..." and "Save Rescue Copy" recovery options when it is a
    /// non-cancelled file-write error. Exposed for unit testing.
    static func enrichedSaveError(
        _ error: Error,
        for document: NSDocument?,
        failedURL: URL?,
        title: String,
        textProvider: @escaping () -> String
    ) -> Error {
        guard !SaveFailure.isUserCancelled(error), SaveFailure.isSaveWriteError(error) else {
            return error
        }
        // A file inside the app (the Help guide) is read-only by design: keep AppKit's own
        // locked-file alert, which offers Duplicate, instead of rescue options.
        if let failedURL, isInsideApp(failedURL) {
            return error
        }
        let nsError = error as NSError
        if nsError.recoveryAttempter is SaveRecoveryAttempter {
            return error
        }
        var userInfo = nsError.userInfo
        userInfo[NSLocalizedRecoveryOptionsErrorKey] = ["Save As…", "Save Rescue Copy", "Cancel"]
        if userInfo[NSLocalizedRecoverySuggestionErrorKey] == nil {
            userInfo[NSLocalizedRecoverySuggestionErrorKey] =
                "Your edits haven’t been lost. Choose “Save As…” to pick another folder, or “Save Rescue Copy” to write a local backup."
        }
        userInfo[NSRecoveryAttempterErrorKey] = SaveRecoveryAttempter(
            document: document,
            failedURL: failedURL,
            title: title,
            textProvider: textProvider
        )
        return NSError(domain: nsError.domain, code: nsError.code, userInfo: userInfo)
    }

    /// Whether `url` is a file inside the app bundle `app` (the running app by default), such as
    /// the Help guide. False when `app` isn't an `.app`, as for the command-line test runners.
    static func isInsideApp(_ url: URL, app: URL = Bundle.main.bundleURL) -> Bool {
        guard url.isFileURL, app.pathExtension == "app" else { return false }
        let appPath = app.resolvingSymlinksInPath().standardizedFileURL.path
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(appPath + "/")
    }
}

final class SaveRecoveryAttempter: NSObject {
    weak var document: NSDocument?
    let failedURL: URL?
    let title: String
    let textProvider: () -> String

    init(document: NSDocument?, failedURL: URL?, title: String, textProvider: @escaping () -> String) {
        self.document = document
        self.failedURL = failedURL
        self.title = title
        self.textProvider = textProvider
    }

    override func attemptRecovery(fromError error: Error, optionIndex recoveryOptionIndex: Int) -> Bool {
        switch recoveryOptionIndex {
        case 0:
            triggerSaveAs(completion: nil)
            return false
        case 1:
            performRescueCopy()
            return false
        default:
            return false
        }
    }

    override func attemptRecovery(
        fromError error: Error,
        optionIndex recoveryOptionIndex: Int,
        delegate: Any?,
        didRecoverSelector: Selector?,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        switch recoveryOptionIndex {
        case 0:
            triggerSaveAs { recovered in
                Self.notify(delegate: delegate, selector: didRecoverSelector, didRecover: recovered, contextInfo: contextInfo)
            }
        case 1:
            performRescueCopy()
            Self.notify(delegate: delegate, selector: didRecoverSelector, didRecover: false, contextInfo: contextInfo)
        default:
            Self.notify(delegate: delegate, selector: didRecoverSelector, didRecover: false, contextInfo: contextInfo)
        }
    }

    private func triggerSaveAs(completion: ((Bool) -> Void)?) {
        Task { @MainActor in
            if let doc = self.document {
                if let completion {
                    let box = SaveDelegateBox(completion: completion)
                    let retained = Unmanaged.passRetained(box).toOpaque()
                    doc.runModalSavePanel(
                        for: .saveAsOperation,
                        delegate: box,
                        didSave: #selector(SaveDelegateBox.document(_:didSave:contextInfo:)),
                        contextInfo: retained
                    )
                } else {
                    doc.saveAs(nil)
                }
                return
            }

            let text = self.textProvider()
            DocumentSaveRecovery.runSaveAsPanel(
                text: text,
                title: self.title,
                originalURL: self.failedURL,
                window: NSApp.keyWindow
            ) { result in
                if case .success = result {
                    completion?(true)
                } else {
                    completion?(false)
                }
            }
        }
    }

    private func performRescueCopy() {
        Task { @MainActor in
            let text = self.textProvider()
            let ext = self.failedURL?.pathExtension ?? "md"
            do {
                _ = try DocumentSaveRecovery.writeEmergencyCopy(
                    text: text,
                    title: self.title,
                    pathExtension: ext,
                    revealInFinder: true
                )
            } catch {
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }

    private static func notify(
        delegate: Any?,
        selector: Selector?,
        didRecover: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        guard let delegate = delegate as AnyObject?,
              let selector,
              let cls = object_getClass(delegate),
              let method = class_getInstanceMethod(cls, selector) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, UnsafeMutableRawPointer?) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        imp(delegate, selector, didRecover, contextInfo)
    }
}

private final class SaveDelegateBox: NSObject {
    let completion: (Bool) -> Void

    init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    @objc func document(_ doc: NSDocument?, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if let contextInfo {
            Unmanaged<SaveDelegateBox>.fromOpaque(contextInfo).release()
        }
        completion(didSave)
    }
}

extension NSDocument {
    @objc func swash_save(
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        self.swash_save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, let reg = DocumentSaveRecovery.registration(for: self) else { return }
                if let error {
                    if !SaveFailure.isUserCancelled(error) {
                        reg.onSaveFailure(SaveFailure.from(error: error, fileURL: url, title: self.displayName))
                    }
                } else {
                    reg.onSaveFailure(nil)
                }
            }
            completionHandler(error)
        }
    }

    @objc func swash_willPresentError(_ error: Error) -> Error {
        let presented = self.swash_willPresentError(error)
        let title = self.displayName ?? self.fileURL?.lastPathComponent ?? "Untitled"
        let failedURL = self.fileURL
        return DocumentSaveRecovery.enrichedSaveError(
            presented,
            for: self,
            failedURL: failedURL,
            title: title,
            textProvider: { [weak self] in
                guard let self else { return "" }
                return MainActor.assumeIsolated {
                    DocumentSaveRecovery.registration(for: self)?.textProvider() ?? ""
                }
            }
        )
    }
}

// MARK: - iOS Export Picker & Rescue Fallback

#elseif os(iOS)
extension DocumentSaveRecovery {
    private static var activeExportDelegate: ExportPickerDelegate?

    /// Stages `<sanitized-title>.md` in temp storage and presents `UIDocumentPickerViewController`
    /// for exporting. Falls back to the system Share Sheet if local staging fails (e.g., 0 bytes free).
    static func presentExportPicker(
        text: String,
        title: String,
        onComplete: @escaping (URL?) -> Void
    ) {
        let baseName = normalizedBaseName(from: title)
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwashExport-\(UUID().uuidString)", isDirectory: true)
        let stagedURL = stagingDir.appendingPathComponent("\(baseName).md")

        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try text.write(to: stagedURL, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            presentShareFallback(text: text)
            onComplete(nil)
            return
        }

        let picker = UIDocumentPickerViewController(forExporting: [stagedURL], asCopy: true)
        let delegate = ExportPickerDelegate(stagingDir: stagingDir) { url in
            activeExportDelegate = nil
            onComplete(url)
        }
        activeExportDelegate = delegate
        picker.delegate = delegate

        IOSPresenter.onPresent?(picker)
        guard let presenter = IOSPresenter.frontmost else {
            try? FileManager.default.removeItem(at: stagingDir)
            activeExportDelegate = nil
            onComplete(nil)
            return
        }
        presenter.present(picker, animated: true)
    }

    static func presentShareFallback(text: String) {
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        IOSPresenter.presentActivity(activity)
    }
}

private final class ExportPickerDelegate: NSObject, UIDocumentPickerDelegate {
    let stagingDir: URL
    let onFinish: (URL?) -> Void

    init(stagingDir: URL, onFinish: @escaping (URL?) -> Void) {
        self.stagingDir = stagingDir
        self.onFinish = onFinish
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        try? FileManager.default.removeItem(at: stagingDir)
        onFinish(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        try? FileManager.default.removeItem(at: stagingDir)
        onFinish(nil)
    }
}
#endif

// MARK: - SaveFailureBanner

#if os(macOS)
struct SaveFailureBanner: View {
    let failure: SaveFailure
    let onSaveAs: () -> Void
    let onRescueCopy: () -> Void
    var onGrantAccess: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text("Couldn’t save “\(failure.title)”")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(failure.errorDescription)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if failure.isPermissionError, let onGrantAccess {
                Button("Grant Access…", action: onGrantAccess)
                    .controlSize(.small)
            }
            Button("Save Rescue Copy", action: onRescueCopy)
                .controlSize(.small)
            Button("Save As…", action: onSaveAs)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(Rectangle().frame(height: 1).foregroundColor(Color(NSColor.separatorColor)), alignment: .bottom)
    }
}

#Preview("macOS Save Failure Banner") {
    @Previewable @State var sample = SaveFailure(
        fileURL: URL(fileURLWithPath: "/Volumes/ReadOnly/Notes.md"),
        title: "Notes.md",
        errorDescription: "The volume is read-only.",
        isPermissionError: false,
        isOutOfSpaceError: false
    )
    SaveFailureBanner(
        failure: sample,
        onSaveAs: {},
        onRescueCopy: {},
        onGrantAccess: nil
    )
    .frame(width: 680)
}

#elseif os(iOS)
struct SaveFailureBanner: View {
    let failure: SaveFailure
    let onSaveAs: () -> Void
    let onRescueCopy: () -> Void
    var onShare: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn’t save “\(failure.title)”")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    Text(failure.errorDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if failure.isOutOfSpaceError, let onShare {
                    Button("Share…", action: onShare)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Button("Rescue Copy", action: onRescueCopy)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Button("Save As…", action: onSaveAs)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

#Preview("iOS Save Failure Banner") {
    @Previewable @State var sample = SaveFailure(
        fileURL: URL(fileURLWithPath: "/tmp/Notes.md"),
        title: "Notes.md",
        errorDescription: "You don’t have permission to write to this folder.",
        isPermissionError: true,
        isOutOfSpaceError: false
    )
    SaveFailureBanner(
        failure: sample,
        onSaveAs: {},
        onRescueCopy: {}
    )
}
#endif
