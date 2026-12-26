//
//  ImageInsertion.swift
//  Swash
//
//  Adds images to a document by drag and drop or paste. Image files and pasted image data
//  (screenshots) are copied into an assets folder beside the document (Settings › Images) and
//  linked with a relative `![](assets/…)`. Images already in the document's folder are linked
//  where they are.
//

#if os(macOS)
import AppKit
import MacAppKitExtras
import UniformTypeIdentifiers
import PixerateMarkdown

enum ImageInsertion {
    static let folderDefaultsKey = ImageAssetStore.folderDefaultsKey
    static let defaultFolderName = ImageAssetStore.defaultFolderName

    /// The folder, relative to the document, that new images are copied into ("" for the document's own folder).
    static var assetsFolderName: String {
        ImageAssetStore.assetsFolderName
    }

    enum Item: Equatable {
        /// An image file on disk.
        case file(URL)
        /// Image data with no file of its own (a screenshot, an image copied from a web page).
        case data(Data, UTType)
    }

    typealias InsertionError = ImageAssetStore.AssetStoreError

    // MARK: Reading the pasteboard

    /// The images on `pasteboard`, or nil when it holds anything else (text with images is pasted as text).
    static func items(on pasteboard: NSPasteboard) -> [Item]? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            let images = urls.filter(isImageFile)
            return images.count == urls.count ? images.map(Item.file) : nil
        }
        // Copied web text carries HTML and a string; only bare image data is an image paste
        guard pasteboard.string(forType: .string) == nil else { return nil }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type) {
                return [type == .png ? .data(data, .png) : .data(data, .tiff)]
            }
        }
        return nil
    }

    nonisolated static func isImageFile(_ url: URL) -> Bool {
        ImageAssetStore.isImageFile(url)
    }

    // MARK: Storing

    /// Copies the images beside the document where needed and returns the Markdown that links them.
    /// Without a document file only existing files can be linked (by file URL).
    static func markdown(for items: [Item], documentURL: URL?, date: Date = Date()) throws -> String {
        var links: [String] = []
        for item in items {
            let url: URL
            switch item {
            case .file(let file):
                guard let documentURL else {
                    links.append(ImageAssetStore.markdownLink(for: file, relativeTo: nil))
                    continue
                }
                url = try ImageAssetStore.copyImageFile(file, besides: documentURL, separator: " ")
            case .data(let data, let type):
                guard let documentURL else { throw InsertionError.untitledDocument }
                url = try write(data, type: type, besides: documentURL, date: date)
            }
            links.append(ImageAssetStore.markdownLink(for: url, relativeTo: documentURL))
        }
        return links.joined(separator: "\n")
    }

    /// The folder the images go into, created if needed.
    static func assetsFolder(besides documentURL: URL) throws -> URL {
        try ImageAssetStore.assetsFolder(besides: documentURL)
    }

    /// Writes pasted image data as a PNG named like a macOS screenshot.
    private static func write(_ data: Data, type: UTType, besides documentURL: URL, date: Date) throws -> URL {
        var png = data
        if type != .png {
            guard let rep = NSBitmapImageRep(data: data), let converted = rep.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding)
            }
            png = converted
        }
        return try ImageAssetStore.writeImageData(
            png,
            besides: documentURL,
            name: nil,
            defaultNamePrefix: "Pasted Image ",
            dateFormat: "yyyy-MM-dd 'at' HH.mm.ss",
            extension: "png",
            separator: " ",
            date: date
        )
    }

    static func uniqueURL(in folder: URL, name: String, extension ext: String) -> URL {
        ImageAssetStore.uniqueURL(in: folder, name: name, extension: ext, separator: " ")
    }

    private static func isInside(_ file: URL, folder: URL) -> Bool {
        ImageAssetStore.isInside(file, folder: folder)
    }

    // MARK: Inserting

    /// Stores the images and inserts their Markdown at the text view's selection, asking for access to
    /// the document's folder first when the sandbox doesn't allow writing there.
    @MainActor
    static func insert(_ items: [Item], documentURL: URL?, in textView: NSTextView, insertMarkdown: @escaping (String) -> Void) {
        let needsFolder = documentURL != nil && items.contains { item in
            if case .file(let url) = item { return !isInside(url, folder: documentURL!.deletingLastPathComponent()) }
            return true
        }
        let finish = {
            do {
                insertMarkdown(try markdown(for: items, documentURL: documentURL))
            } catch {
                present(error, in: textView.window)
            }
        }
        guard needsFolder, let folder = documentURL?.deletingLastPathComponent() else {
            finish()
            return
        }
        FolderAccessManager.shared.ensureAccess(for: folder)
        if FileManager.default.isWritableFile(atPath: folder.path) {
            finish()
            return
        }
        // Keep the drop point while the access panel is up
        let selection = textView.selectedRange()
        FolderAccessManager.shared.promptForAccess(to: folder, window: textView.window) { granted in
            guard granted, FileManager.default.isWritableFile(atPath: folder.path) else {
                present(InsertionError.noFolderAccess(folder), in: textView.window)
                return
            }
            textView.setSelectedRange(selection)
            finish()
        }
    }

    @MainActor
    private static func present(_ error: Error, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "The image couldn’t be added."
        alert.informativeText = error.localizedDescription
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
#endif
