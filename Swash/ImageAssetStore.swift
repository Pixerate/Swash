//
//  ImageAssetStore.swift
//  Swash
//
//  Cross-platform storage helpers for saving, copying, and linking image assets
//  in an assets folder beside a Markdown document.
//

import Foundation
import UniformTypeIdentifiers
import PixerateMarkdown

enum ImageAssetStore {
    static let folderDefaultsKey = "imageAssetsFolder"
    static let defaultFolderName = "assets"

    /// The folder, relative to the document, that new images are stored in ("" for the document's own folder).
    static var assetsFolderName: String {
        let name = UserDefaults.standard.string(forKey: folderDefaultsKey) ?? defaultFolderName
        return name.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespacesAndNewlines))
    }

    enum AssetStoreError: LocalizedError, Equatable {
        case untitledDocument
        case noFolderAccess(URL)

        var errorDescription: String? {
            switch self {
            case .untitledDocument:
                return "Save the document first, so the image can be stored beside it."
            case .noFolderAccess(let folder):
                return "Swash doesn’t have permission to add files to “\(folder.lastPathComponent)”."
            }
        }
    }

    nonisolated static func isImageFile(_ url: URL) -> Bool {
        guard url.isFileURL, let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
    }

    nonisolated static func isInside(_ file: URL, folder: URL) -> Bool {
        let folderPath = folder.standardizedFileURL.path
        return file.standardizedFileURL.path.hasPrefix(folderPath.hasSuffix("/") ? folderPath : folderPath + "/")
    }

    /// The folder the images go into, created if needed.
    static func assetsFolder(besides documentURL: URL) throws -> URL {
        let folder = documentURL.deletingLastPathComponent()
        let name = assetsFolderName
        guard !name.isEmpty else { return folder }
        let assets = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        return assets
    }

    /// Strips path separators and traversal segments from an untrusted filename.
    nonisolated static func sanitizeFilename(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == "." || cleaned == ".." {
            return ""
        }
        return cleaned
    }

    /// Returns a collision-free URL inside `folder` using `separator` (e.g. `" "` on macOS, `"-"` on iOS).
    static func uniqueURL(in folder: URL, name: String, extension ext: String, separator: String = "-") -> URL {
        let sanitized = sanitizeFilename(name)
        let baseName = sanitized.isEmpty ? "Image" : sanitized
        let cleanExt = sanitizeFilename(ext)
        let resolvedExt = cleanExt.isEmpty ? "png" : cleanExt

        var candidate = folder.appendingPathComponent(baseName).appendingPathExtension(resolvedExt)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(baseName)\(separator)\(counter)").appendingPathExtension(resolvedExt)
            counter += 1
        }
        return candidate
    }

    /// Links `file` in place when it is already inside `documentURL`'s folder; otherwise copies it into `assets/`.
    static func copyImageFile(_ file: URL, besides documentURL: URL, separator: String = "-") throws -> URL {
        if isInside(file, folder: documentURL.deletingLastPathComponent()) {
            return file
        }
        let destination = uniqueURL(
            in: try assetsFolder(besides: documentURL),
            name: file.deletingPathExtension().lastPathComponent,
            extension: file.pathExtension,
            separator: separator
        )
        try FileManager.default.copyItem(at: file, to: destination)
        return destination
    }

    /// Writes `data` atomically into the assets folder beside `documentURL` with a unique filename.
    static func writeImageData(
        _ data: Data,
        besides documentURL: URL,
        name: String?,
        defaultNamePrefix: String,
        dateFormat: String,
        extension ext: String,
        separator: String,
        date: Date = Date()
    ) throws -> URL {
        let sanitized = name.map(sanitizeFilename) ?? ""
        let baseName: String
        if !sanitized.isEmpty {
            baseName = sanitized
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = dateFormat
            baseName = "\(defaultNamePrefix)\(formatter.string(from: date))"
        }
        let destination = uniqueURL(
            in: try assetsFolder(besides: documentURL),
            name: baseName,
            extension: ext,
            separator: separator
        )
        try data.write(to: destination, options: .withoutOverwriting)
        return destination
    }

    /// Formats a Markdown image link with escaped alt text and a path relative to `documentURL` when available.
    static func markdownLink(for savedURL: URL, relativeTo documentURL: URL?, alt: String? = nil) -> String {
        let rawAlt = alt ?? savedURL.deletingPathExtension().lastPathComponent
        let escaped = rawAlt
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let source = documentURL.map { MarkdownImageSource.source(for: savedURL, relativeTo: $0) } ?? savedURL.absoluteString
        return "![\(escaped)](\(source))"
    }
}
