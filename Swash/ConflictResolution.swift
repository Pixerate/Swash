//
//  ConflictResolution.swift
//  Swash
//
//  iCloud version conflicts: when another device saved the same document, offer to choose which
//  version to keep instead of leaving the conflict unresolved.
//

import SwiftUI
import MacAppKitExtras
#if os(macOS)
import AppKit
#endif

enum DocumentConflicts {
    struct VersionChoice: Identifiable {
        let id: Int
        let version: NSFileVersion?
        let title: String
        let detail: String
        let preview: String
    }

    static func unresolved(at url: URL) -> [NSFileVersion] {
        NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
    }

    /// Marks every conflict at `url` resolved and returns the text of `chosen` when it is one of
    /// the conflicting versions (nil keeps the current text). Resolved conflict versions are removed.
    static func resolve(at url: URL, keeping chosen: NSFileVersion?) throws -> String? {
        var replacement: String? = nil
        if let chosen = chosen, chosen != NSFileVersion.currentVersionOfItem(at: url) {
            let data = try Data(contentsOf: chosen.url)
            guard let text = SwashDocument.decode(data) else { throw CocoaError(.fileReadUnknownStringEncoding) }
            replacement = text
        }
        for conflict in unresolved(at: url) {
            conflict.isResolved = true
            try? conflict.remove()
        }
        return replacement
    }

    /// Strips invalid filename characters and falls back to `"other device"` when empty or nil.
    static func sanitizedDeviceName(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "other device"
        }
        let invalidCharacters = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
        let cleaned = raw.components(separatedBy: invalidCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "other device" : cleaned
    }

    /// Generates non-colliding file URLs by appending integer suffixes if a file already exists at the destination path.
    static func uniqueURL(in folder: URL, name: String, extension ext: String) -> URL {
        var counter = 1
        while true {
            let candidateName = counter == 1 ? name : "\(name) \(counter)"
            let candidateURL = ext.isEmpty
                ? folder.appendingPathComponent(candidateName)
                : folder.appendingPathComponent(candidateName).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            counter += 1
        }
    }

    /// Saves every unresolved conflict version as a separate file named `Name (from <device>).md` beside
    /// `url`, then marks all conflicts resolved and removes them. Returns the URLs of the created files.
    @MainActor
    static func resolveKeepingBoth(at url: URL) throws -> [URL] {
        let conflicts = unresolved(at: url)
        guard !conflicts.isEmpty else { return [] }
        let folder = url.deletingLastPathComponent()
        _ = FolderAccessManager.shared.ensureAccess(for: folder)
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var createdURLs: [URL] = []
        for conflict in conflicts {
            let device = sanitizedDeviceName(conflict.localizedNameOfSavingComputer)
            let name = "\(baseName) (from \(device))"
            let targetURL = uniqueURL(in: folder, name: name, extension: ext)
            let data = try Data(contentsOf: conflict.url)
            try data.write(to: targetURL, options: .atomic)
            createdURLs.append(targetURL)
        }
        for conflict in conflicts {
            conflict.isResolved = true
            try? conflict.remove()
        }
        return createdURLs
    }

    static func preview(of version: NSFileVersion) -> String {
        guard let data = try? Data(contentsOf: version.url), let text = SwashDocument.decode(data) else { return "" }
        let flattened = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return String(flattened.prefix(160))
    }

    static func choices(at url: URL) -> [VersionChoice] {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        #if os(macOS)
        let defaultDevice = "this Mac"
        #else
        let defaultDevice = "this device"
        #endif
        func describe(_ version: NSFileVersion?) -> String {
            let date = version?.modificationDate.map { formatter.string(from: $0) } ?? "Unknown date"
            let device = version?.localizedNameOfSavingComputer ?? defaultDevice
            return "\(date) — \(device)"
        }
        let current = NSFileVersion.currentVersionOfItem(at: url)
        var rows = [VersionChoice(id: 0, version: current, title: "This Version", detail: describe(current),
                                  preview: current.map { preview(of: $0) } ?? "")]
        for (index, conflict) in unresolved(at: url).enumerated() {
            rows.append(VersionChoice(id: index + 1, version: conflict, title: "Other Version",
                                      detail: describe(conflict), preview: preview(of: conflict)))
        }
        return rows
    }
}

#if os(macOS)
struct ConflictBanner: View {
    let count: Int
    let onResolve: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.icloud")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.orange)
            Text(count == 1 ? "This document was also changed on another device."
                            : "This document was also changed on \(count) other devices.")
                .font(.system(size: 12))
                .lineLimit(1)
            Spacer()
            Button("Resolve…", action: onResolve)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(Rectangle().frame(height: 1).foregroundColor(Color(NSColor.separatorColor)), alignment: .bottom)
    }
}

struct RecreatedFileBanner: View {
    let fileName: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.orange)
            Text("“\(fileName)” was deleted by another app and recreated to keep your unsaved changes.")
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("DismissRecreatedFileBannerButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
        .overlay(Rectangle().frame(height: 1).foregroundColor(Color(NSColor.separatorColor)), alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("RecreatedFileBanner")
    }
}

/// Lists the current version and each conflicting one; the chosen version is kept.
struct ConflictResolutionSheet: View {
    let url: URL
    let onKeep: (NSFileVersion?) -> Void
    let onKeepBoth: () -> Void
    let onCancel: () -> Void

    @State private var selection = 0

    var body: some View {
        let rows = DocumentConflicts.choices(at: url)
        VStack(alignment: .leading, spacing: 14) {
            Text("Which version of “\(url.lastPathComponent)” do you want to keep?")
                .font(.headline)
            Text("Versions not chosen are permanently deleted. Keeping another version replaces this document’s text (which you can undo). Choose “Keep Both” to save the other version as a separate file next to this document.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Version", selection: $selection) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.system(size: 13, weight: .semibold))
                        Text(row.detail).font(.system(size: 11)).foregroundColor(.secondary)
                        if !row.preview.isEmpty {
                            Text(row.preview).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                    .tag(row.id)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            HStack {
                Button("Keep Both", action: onKeepBoth)
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Keep Version") {
                    onKeep(rows.first { $0.id == selection }?.version)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
#elseif os(iOS)
struct ConflictBanner: View {
    let count: Int
    let onResolve: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.icloud")
                .foregroundStyle(.orange)
            Text(count == 1 ? "This document was also changed on another device."
                            : "This document was also changed on \(count) other devices.")
                .font(.footnote)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("Resolve…", action: onResolve)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("ResolveConflictsButton")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

/// Lists the current version and each conflicting one; the chosen version is kept.
struct ConflictResolutionSheet: View {
    let url: URL
    let onKeep: (NSFileVersion?) -> Void
    let onKeepBoth: () -> Void
    let onCancel: () -> Void

    @State private var selection = 0

    var body: some View {
        let rows = DocumentConflicts.choices(at: url)
        NavigationStack {
            Form {
                Section {
                    ForEach(rows) { row in
                        Button {
                            selection = row.id
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(row.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !row.preview.isEmpty {
                                        Text(row.preview)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                                if selection == row.id {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selection == row.id ? .isSelected : [])
                    }
                } header: {
                    Text("Which version of “\(url.lastPathComponent)” do you want to keep?")
                        .textCase(nil)
                } footer: {
                    Text("Versions not chosen are permanently deleted. Keeping another version replaces this document’s text (which you can undo).")
                }

                Section {
                    Button("Keep Both", action: onKeepBoth)
                } footer: {
                    Text("Saves the other version as a separate file next to this document.")
                }
            }
            .navigationTitle("Resolve Conflict")
            .navigationBarTitleDisplayMode(.inline)
            .sheetRootNavigation()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Keep") {
                        onKeep(rows.first { $0.id == selection }?.version)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
#endif

#Preview("Conflict Banner") {
    ConflictBanner(count: 1, onResolve: {})
}

#Preview("Conflict Resolution Sheet") {
    ConflictResolutionSheet(url: URL(fileURLWithPath: "/tmp/Notes.md"), onKeep: { _ in }, onKeepBoth: {}, onCancel: {})
}

#if os(macOS)
#Preview("Recreated File Banner") {
    RecreatedFileBanner(fileName: "Notes.md", onDismiss: {})
}
#endif
