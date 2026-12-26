//
//  IOSImageInsertion.swift
//  Swash
//
//  iOS clipboard paste, drag-and-drop, and picker image normalization and asset saving.
//

#if os(iOS)
import ImageIO
import MacAppKitExtras
import PixerateMarkdown
import UIKit
import UniformTypeIdentifiers

enum IOSImageInsertion {
    enum Item: Sendable {
        /// An image file already on disk (linked in place if inside the document's folder).
        case file(URL)
        /// Normalized image bytes with an extension matching the encoded format.
        case data(Data, extension: String, name: String?)
    }

    nonisolated private static let webSafeTypes: [(type: UTType, ext: String)] = [
        (.png, "png"),
        (.jpeg, "jpg"),
        (.gif, "gif"),
        (.webP, "webp"),
    ]

    // MARK: Format Normalization (off main thread)

    /// Keeps PNG/JPEG/GIF/WebP as-is with a matching extension, and converts other formats
    /// (e.g. HEIC, TIFF) to PNG if they have transparency or JPEG (quality 0.9, upright) if opaque.
    nonisolated static func normalizeImageData(_ data: Data, sourceType: UTType? = nil) -> (data: Data, extension: String)? {
        guard !data.isEmpty else { return nil }
        let detectedType: UTType? = {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let identifier = CGImageSourceGetType(source) as String? else {
                return nil
            }
            return UTType(identifier)
        }()
        let effectiveType = detectedType ?? sourceType
        if let effectiveType {
            for entry in webSafeTypes where effectiveType.conforms(to: entry.type) {
                return (data, entry.ext)
            }
        }
        guard let image = UIImage(data: data) else { return nil }
        return normalizeUIImage(image)
    }

    /// Encodes `image` as PNG when it has an alpha channel, or upright JPEG (0.9) when opaque.
    nonisolated static func normalizeUIImage(_ image: UIImage) -> (data: Data, extension: String)? {
        guard let cgImage = image.cgImage else { return nil }
        let hasAlpha: Bool
        switch cgImage.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            hasAlpha = true
        default:
            hasAlpha = false
        }

        let uprightImage: UIImage
        if image.imageOrientation == .up {
            uprightImage = image
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = !hasAlpha
            let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
            uprightImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: image.size))
            }
        }

        if hasAlpha {
            guard let png = uprightImage.pngData() else { return nil }
            return (png, "png")
        } else {
            guard let jpeg = uprightImage.jpegData(compressionQuality: 0.9) else { return nil }
            return (jpeg, "jpg")
        }
    }

    // MARK: Pasteboard

    /// Whether `pasteboard` holds pasteable images (and not Swash Markdown, rich text, or plain text).
    static func hasPasteableImages(on pasteboard: UIPasteboard = .general) -> Bool {
        if pasteboard.contains(pasteboardTypes: [EditorClipboard.swashMarkdownType]) { return false }
        if EditorClipboard.markdownForPaste(from: pasteboard) != nil { return false }
        if pasteboard.string != nil { return false }
        if pasteboard.hasImages { return true }
        return pasteboard.itemProviders.contains { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
    }

    /// Extracts and normalizes image items from `pasteboard` off the main thread.
    static func loadPasteboardItems(from pasteboard: UIPasteboard = .general) async -> [Item]? {
        guard hasPasteableImages(on: pasteboard) else { return nil }
        let imageProviders = pasteboard.itemProviders.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
        let fallbackImages = pasteboard.images ?? []

        if !imageProviders.isEmpty {
            let loaded = await loadItems(from: imageProviders)
            if !loaded.isEmpty { return loaded }
        }
        if !fallbackImages.isEmpty {
            let converted = await Task.detached(priority: .userInitiated) {
                fallbackImages.compactMap { image -> Item? in
                    guard let normalized = normalizeUIImage(image) else { return nil }
                    return .data(normalized.data, extension: normalized.extension, name: nil)
                }
            }.value
            return converted.isEmpty ? nil : converted
        }
        return nil
    }

    // MARK: Drag-and-Drop & Item Providers

    /// Maps `originalOffset` in `oldText` to the matching insertion offset in `newText` if the
    /// document was edited while an asynchronous drop was loading, without overwriting new text.
    nonisolated static func adjustedOffset(_ originalOffset: Int, from oldText: String, to newText: String) -> Int {
        if oldText == newText { return originalOffset }
        let oldNS = oldText as NSString
        let newNS = newText as NSString
        let minLength = min(oldNS.length, newNS.length)
        var prefix = 0
        while prefix < minLength && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }
        if prefix > 0 && CFStringIsSurrogateHighCharacter(oldNS.character(at: prefix - 1)) {
            prefix -= 1
        }
        var suffix = 0
        while suffix < minLength - prefix &&
              oldNS.character(at: oldNS.length - 1 - suffix) == newNS.character(at: newNS.length - 1 - suffix) {
            suffix += 1
        }
        if suffix > 0 && CFStringIsSurrogateLowCharacter(oldNS.character(at: oldNS.length - suffix)) {
            suffix -= 1
        }

        let clamped = max(0, min(originalOffset, oldNS.length))
        if clamped <= prefix {
            return clamped
        }
        if clamped >= oldNS.length - suffix {
            return clamped + (newNS.length - oldNS.length)
        }
        return max(prefix, min(clamped, newNS.length - suffix))
    }

    /// True when `session` carries at least one item and every item is an image (not a text drag).
    static func isImageDrop(_ session: UIDropSession) -> Bool {
        guard !session.items.isEmpty else { return false }
        return session.items.allSatisfy { item in
            let provider = item.itemProvider
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
               !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                return false
            }
            return provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        }
    }

    /// Loads and normalizes image `NSItemProvider`s in order off the main thread.
    static func loadItems(from providers: [NSItemProvider]) async -> [Item] {
        var results: [Item] = []
        for provider in providers {
            if let item = await loadItem(from: provider) {
                results.append(item)
            }
        }
        return results
    }

    private static func loadItem(from provider: NSItemProvider) async -> Item? {
        let suggestedName = provider.suggestedName
        let preferredType = preferredImageType(for: provider)

        if let data = await loadData(from: provider, typeIdentifier: preferredType.identifier) {
            return await Task.detached(priority: .userInitiated) {
                guard let normalized = normalizeImageData(data, sourceType: preferredType) else { return nil }
                return Item.data(normalized.data, extension: normalized.extension, name: suggestedName)
            }.value
        }

        if let (data, fileName, fileType) = await loadFileData(from: provider, typeIdentifier: UTType.image.identifier) {
            return await Task.detached(priority: .userInitiated) {
                guard let normalized = normalizeImageData(data, sourceType: fileType) else { return nil }
                return Item.data(normalized.data, extension: normalized.extension, name: suggestedName ?? fileName)
            }.value
        }

        if provider.canLoadObject(ofClass: UIImage.self), let image = await loadUIImage(from: provider) {
            return await Task.detached(priority: .userInitiated) {
                guard let normalized = normalizeUIImage(image) else { return nil }
                return Item.data(normalized.data, extension: normalized.extension, name: suggestedName)
            }.value
        }

        return nil
    }

    private static func preferredImageType(for provider: NSItemProvider) -> UTType {
        let registered = provider.registeredContentTypes
        for entry in webSafeTypes {
            if let match = registered.first(where: { $0.conforms(to: entry.type) }) {
                return match
            }
        }
        return registered.first(where: { $0.conforms(to: .image) }) ?? .image
    }

    private static func loadData(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private static func loadFileData(from provider: NSItemProvider, typeIdentifier: String) async -> (Data, String?, UTType?)? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url, let data = try? Data(contentsOf: url) else {
                    continuation.resume(returning: nil)
                    return
                }
                let fileName = url.deletingPathExtension().lastPathComponent
                let fileType = UTType(filenameExtension: url.pathExtension)
                continuation.resume(returning: (data, fileName, fileType))
            }
        }
    }

    private static func loadUIImage(from provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                continuation.resume(returning: object as? UIImage)
            }
        }
    }

    // MARK: Storing & Folder Access

    /// Ensures folder write access, saves `items` beside `documentURL`, and calls `completion` with
    /// the formatted Markdown links (or `nil` if untitled, access was denied, or saving failed).
    static func storeAndFormat(
        _ items: [Item],
        documentURL: URL?,
        presenter: UIViewController?,
        date: Date = Date(),
        completion: @escaping (String?) -> Void
    ) {
        guard !items.isEmpty else {
            completion(nil)
            return
        }
        guard let documentURL else {
            presentAlert(for: ImageAssetStore.AssetStoreError.untitledDocument, from: presenter)
            completion(nil)
            return
        }

        let folder = documentURL.deletingLastPathComponent()
        let needsFolderWrite = items.contains { item in
            if case .file(let url) = item {
                return !ImageAssetStore.isInside(url, folder: folder)
            }
            return true
        }

        let finish = {
            do {
                let markdown = try markdownLinks(for: items, documentURL: documentURL, date: date)
                completion(markdown)
            } catch {
                presentAlert(for: error, from: presenter)
                completion(nil)
            }
        }

        guard needsFolderWrite else {
            finish()
            return
        }

        FolderAccessManager.shared.ensureAccess(for: folder)
        if FileManager.default.isWritableFile(atPath: folder.path) {
            finish()
            return
        }

        FolderAccessManager.shared.promptForAccess(to: folder, window: presenter?.view.window) { granted in
            guard granted, FileManager.default.isWritableFile(atPath: folder.path) else {
                presentAlert(for: ImageAssetStore.AssetStoreError.noFolderAccess(folder), from: presenter)
                completion(nil)
                return
            }
            finish()
        }
    }

    static func markdownLinks(for items: [Item], documentURL: URL, date: Date = Date()) throws -> String {
        var links: [String] = []
        for item in items {
            let url: URL
            switch item {
            case .file(let file):
                url = try ImageAssetStore.copyImageFile(file, besides: documentURL, separator: "-")
            case .data(let data, let ext, let name):
                url = try ImageAssetStore.writeImageData(
                    data,
                    besides: documentURL,
                    name: name,
                    defaultNamePrefix: "Image-",
                    dateFormat: "yyyyMMdd-HHmmss",
                    extension: ext,
                    separator: "-",
                    date: date
                )
            }
            links.append(ImageAssetStore.markdownLink(for: url, relativeTo: documentURL))
        }
        return links.joined(separator: "\n")
    }

    static func presentAlert(for error: Error, from presenter: UIViewController?) {
        let alert = UIAlertController(
            title: "The image couldn’t be added.",
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))

        guard let target = topPresenter(from: presenter) else { return }
        target.present(alert, animated: true)
    }

    private static func topPresenter(from initial: UIViewController?) -> UIViewController? {
        var current = initial ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
#endif
