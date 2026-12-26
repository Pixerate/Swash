//
//  TypingPerformanceTests.swift
//  SwashiOSTests
//
//  Measures iPad typing-path latency across 4 workloads and enforces parse-count and
//  attachment-reuse invariants for incremental restyling.
//

import SwiftUI
import UIKit
import XCTest
import PixerateMarkdown
@testable import Swash

@MainActor
final class TypingPerformanceTests: XCTestCase {
    private var harnesses: [EditorHarness] = []
    private var windows: [UIWindow] = []
    private var savedDefaults: [String: Any?] = [:]
    private var savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
    private let keys = [
        WritingPartnerDefaults.mode,
        WritingPartnerDefaults.spelling,
        WritingPartnerDefaults.stats,
        WritingPartnerDefaults.introShown,
        WritingPartnerDefaults.undoReminderShown,
    ]

    override func setUp() async throws {
        try await super.setUp()
        let defaults = UserDefaults.standard
        for key in keys { savedDefaults[key] = defaults.object(forKey: key) }
        defaults.set(WritingPartnerMode.off.rawValue, forKey: WritingPartnerDefaults.mode)
        defaults.set(false, forKey: WritingPartnerDefaults.spelling)
        defaults.removeObject(forKey: WritingPartnerDefaults.stats)
        WritingPartnerDefaults.setIntroShown(true, defaults)
        WritingPartnerDefaults.setUndoReminderShown(true, defaults)
        savedCopyeditAvailable = WritingBandleaderFactory.isCopyeditAvailable
        WritingBandleaderFactory.isCopyeditAvailable = { true }
    }

    override func tearDown() async throws {
        TypingProfiler.enabled = false
        for harness in harnesses { harness.tearDown() }
        harnesses.removeAll()
        for window in windows {
            window.isHidden = true
            window.rootViewController = nil
        }
        windows.removeAll()
        WritingBandleaderFactory.isCopyeditAvailable = savedCopyeditAvailable
        let defaults = UserDefaults.standard
        for (key, value) in savedDefaults {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try await super.tearDown()
    }

    // MARK: - Deterministic Regression Tests

    func testSingleParsePerKeystroke() throws {
        let harness = try EditorHarness(Self.longProse(wordTarget: 500), size: CGSize(width: 1024, height: 1366))
        harnesses.append(harness)
        harness.setWritingOptions(WritingOptions(), formattingEnabled: true)
        harness.pumpUntilStyled()
        harness.textView.becomeFirstResponder()
        harness.caret(after: "Section 3")
        harness.pump(0.05)

        TypingProfiler.reset()
        TypingProfiler.enabled = true
        let keystrokes = 5
        for ch in "hello" {
            typeOneCharacter(String(ch), in: harness)
        }
        TypingProfiler.enabled = false

        let totalParses = TypingProfiler.highlightParseCount + TypingProfiler.activeFormatsParseCount
        XCTAssertLessThanOrEqual(
            totalParses,
            keystrokes,
            "Expected at most 1 parse per keystroke, got \(totalParses) across \(keystrokes) keystrokes " +
            "(highlight=\(TypingProfiler.highlightParseCount), activeFormats=\(TypingProfiler.activeFormatsParseCount))"
        )
    }

    func testIncrementalRestyleReusesTableAndImageAttachments() throws {
        let imageURL = try makeTestPNGFile()
        let baseURL = imageURL.deletingLastPathComponent().appendingPathComponent("note.md")
        let markdown = """
        # Rich Note

        | Col A | Col B | Col C |
        | --- | --- | --- |
        | 1 | 2 | 3 |
        | 4 | 5 | 6 |

        After table: alpha

        ![Sample](sample.png)

        After image: beta
        """
        let harness = try EditorHarness(markdown, size: CGSize(width: 1024, height: 1366))
        harnesses.append(harness)
        harness.setWritingOptions(WritingOptions(), formattingEnabled: true, baseURL: baseURL)
        harness.pumpUntilStyled()
        harness.textView.becomeFirstResponder()
        harness.window.layoutIfNeeded()

        let initialTables = harness.attachments().compactMap { $0.attachment as? TableTextAttachment }
        XCTAssertEqual(initialTables.count, 1)
        let initialHost = try XCTUnwrap(initialTables.first?.host)
        let initialImages = harness.attachments().compactMap { $0.attachment as? ImageTextAttachment }
        XCTAssertEqual(initialImages.count, 1)
        let initialImageAttachment = try XCTUnwrap(initialImages.first)

        // Type right after the table
        harness.caret(after: "After table: alpha")
        TypingProfiler.reset()
        TypingProfiler.enabled = true
        for ch in " more" {
            typeOneCharacter(String(ch), in: harness)
        }
        TypingProfiler.enabled = false

        let tablesAfter = harness.attachments().compactMap { $0.attachment as? TableTextAttachment }
        XCTAssertEqual(tablesAfter.count, 1)
        XCTAssertTrue(tablesAfter.first?.host === initialHost, "Table UIHostingController must be reused when typing in the following paragraph")
        XCTAssertEqual(TypingProfiler.tableHostCreateCount, 0, "No new table UIHostingController should be created")

        // Type right after the image
        harness.caret(after: "After image: beta")
        TypingProfiler.reset()
        TypingProfiler.enabled = true
        for ch in " text" {
            typeOneCharacter(String(ch), in: harness)
        }
        TypingProfiler.enabled = false

        let imagesAfter = harness.attachments().compactMap { $0.attachment as? ImageTextAttachment }
        XCTAssertEqual(imagesAfter.count, 1)
        XCTAssertTrue(imagesAfter.first === initialImageAttachment, "ImageTextAttachment must be reused when typing in the following paragraph")
        XCTAssertEqual(TypingProfiler.imageAttachmentCreateCount, 0, "No new ImageTextAttachment should be created")
    }

    // MARK: - 4-Workload Benchmark

    func testMeasureFourWorkloadsOnIPad() throws {
        let w1 = try measureHarnessWorkload(
            name: "1_short_note",
            markdown: "# Quick Note\n\nThis is a short note with a few words to test baseline typing.",
            anchor: "baseline typing.",
            baseURL: nil
        )

        let w2 = try measureHarnessWorkload(
            name: "2_long_5000w",
            markdown: Self.longProse(wordTarget: 5000),
            anchor: "Section 15",
            baseURL: nil
        )

        let imageURL = try makeTestPNGFile()
        let richBaseURL = imageURL.deletingLastPathComponent().appendingPathComponent("rich.md")
        let w3 = try measureHarnessWorkload(
            name: "3_tables_images_code",
            markdown: Self.richDocument(),
            anchor: "Paragraph right after table",
            baseURL: richBaseURL
        )

        let w4 = try measureFullContentViewWorkload(name: "4_partner_quicktype_outline")

        let report = [w1, w2, w3, w4].map(\.formatted).joined(separator: "\n")
        print("\n=== IPAD TYPING BENCHMARK REPORT ===\n\(report)\n====================================\n")
    }

    // MARK: - Helpers

    private struct WorkloadResult {
        let name: String
        let keystrokes: Int
        let p50Ms: Double
        let p95Ms: Double
        let breakdown: String

        var formatted: String {
            String(format: "%@ (n=%d): p50=%.2f ms, p95=%.2f ms | %@", name, keystrokes, p50Ms, p95Ms, breakdown)
        }
    }

    private func measureHarnessWorkload(name: String, markdown: String, anchor: String, baseURL: URL?) throws -> WorkloadResult {
        let harness = try EditorHarness(markdown, size: CGSize(width: 1024, height: 1366))
        harnesses.append(harness)
        if baseURL != nil {
            harness.setWritingOptions(WritingOptions(), formattingEnabled: true, baseURL: baseURL)
            harness.pumpUntilStyled()
        } else {
            harness.setWritingOptions(WritingOptions(), formattingEnabled: true)
            harness.pumpUntilStyled()
        }
        harness.textView.becomeFirstResponder()
        harness.caret(after: anchor)
        harness.pump(0.05)

        // Warmup
        for ch in "warm " { typeOneCharacter(String(ch), in: harness) }

        TypingProfiler.reset()
        TypingProfiler.enabled = true
        let sampleText = "abcdefghijklmnopqrstuvwxyz1234"
        var samples: [Double] = []
        samples.reserveCapacity(sampleText.count)
        for ch in sampleText {
            let t0 = CFAbsoluteTimeGetCurrent()
            typeOneCharacter(String(ch), in: harness)
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            samples.append(dt)
        }
        TypingProfiler.enabled = false

        return makeResult(name: name, samples: samples)
    }

    private func measureFullContentViewWorkload(name: String) throws -> WorkloadResult {
        UserDefaults.standard.set(WritingPartnerMode.copyedit.rawValue, forKey: WritingPartnerDefaults.mode)
        let text = Self.longProse(wordTarget: 2500)
        final class DocBox {
            var document: SwashDocument
            init(_ document: SwashDocument) { self.document = document }
            nonisolated deinit {}
        }
        let box = DocBox(SwashDocument(text: text))
        let binding = Binding(get: { box.document }, set: { box.document = $0 })
        let host = UIHostingController(rootView: AnyView(NavigationStack {
            IOSContentView(document: binding, fileURL: nil, startingIn: .writing)
        }))
        host.traitOverrides.horizontalSizeClass = .regular

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        windows.append(window)
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: 1366)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()

        let deadline = Date().addingTimeInterval(15)
        var foundTextView: StyledUITextView?
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let tv = EditorHarness.find(StyledUITextView.self, in: host.view),
               (tv.coordinator?.fullPassCount ?? 0) > 0 {
                foundTextView = tv
                break
            }
        }
        let textView = try XCTUnwrap(foundTextView, "StyledUITextView did not appear")
        textView.autocorrectionType = .yes
        textView.becomeFirstResponder()

        let ns = textView.textStorage.string as NSString
        let anchorRange = ns.range(of: "Section 10")
        XCTAssertNotEqual(anchorRange.location, NSNotFound)
        textView.selectedRange = NSRange(location: NSMaxRange(anchorRange), length: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        func step(_ ch: String) {
            let range = textView.selectedRange
            guard textView.delegate?.textView?(textView, shouldChangeTextIn: range, replacementText: ch) ?? true,
                  let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let tr = textView.textRange(from: start, to: end) else { return }
            textView.replace(tr, withText: ch)
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            let styleDeadline = Date().addingTimeInterval(5)
            while textView.coordinator?.isRestylePending == true, Date() < styleDeadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            window.layoutIfNeeded()
        }

        for ch in "warm " { step(String(ch)) }

        TypingProfiler.reset()
        TypingProfiler.enabled = true
        let sampleText = "abcdefghijklmnopqrstuvwxyz1234"
        var samples: [Double] = []
        samples.reserveCapacity(sampleText.count)
        for ch in sampleText {
            let t0 = CFAbsoluteTimeGetCurrent()
            step(String(ch))
            let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            samples.append(dt)
        }
        TypingProfiler.enabled = false

        return makeResult(name: name, samples: samples)
    }

    private func makeResult(name: String, samples: [Double]) -> WorkloadResult {
        let sorted = samples.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95Index = min(sorted.count - 1, Int(Double(sorted.count) * 0.95))
        let p95 = sorted[p95Index]
        let n = Double(samples.count)
        let breakdown = String(
            format: "parses=(hi:%d,bar:%d) hosts=%d imgs=%d docProps=%d rawScans=%d | didChg=%.2f updUI=%.2f hiInc=%.2f(parse=%.2f,styler=%.2f,coll=%.2f,copy=%.2f,fin=%.2f) bar=%.2f tblLay=%.2f codeLay=%.2f share=%.2f unread=%.2f title=%.2f",
            TypingProfiler.highlightParseCount,
            TypingProfiler.activeFormatsParseCount,
            TypingProfiler.tableHostCreateCount,
            TypingProfiler.imageAttachmentCreateCount,
            TypingProfiler.documentPropertiesApplyCount,
            TypingProfiler.updateUIViewRawScanCount,
            TypingProfiler.textViewDidChangeMs / n,
            TypingProfiler.updateUIViewMs / n,
            TypingProfiler.highlightIncrementallyMs / n,
            TypingProfiler.highlightParseMs / n,
            TypingProfiler.highlightStylerMs / n,
            TypingProfiler.collapseAttachmentsMs / n,
            TypingProfiler.copyToStorageMs / n,
            TypingProfiler.finishStylingMs / n,
            TypingProfiler.refreshFormattingBarMs / n,
            TypingProfiler.layoutTableViewsMs / n,
            TypingProfiler.layoutCodeBadgeButtonsMs / n,
            TypingProfiler.documentShareBridgeMs / n,
            TypingProfiler.unreadableFolderURLMs / n,
            TypingProfiler.titleSuggestionMs / n
        )
        return WorkloadResult(name: name, keystrokes: samples.count, p50Ms: p50, p95Ms: p95, breakdown: breakdown)
    }

    private func typeOneCharacter(_ ch: String, in harness: EditorHarness) {
        let tv = harness.textView
        let range = tv.selectedRange
        guard tv.delegate?.textView?(tv, shouldChangeTextIn: range, replacementText: ch) ?? true,
              let start = tv.position(from: tv.beginningOfDocument, offset: range.location),
              let end = tv.position(from: start, offset: range.length),
              let tr = tv.textRange(from: start, to: end) else { return }
        tv.replace(tr, withText: ch)
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        let deadline = Date().addingTimeInterval(5)
        while harness.coordinator.isRestylePending, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        harness.window.layoutIfNeeded()
    }

    private func makeTestPNGFile() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SwashTypingPerf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("sample.png")
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120))
        let img = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        }
        let data = try XCTUnwrap(img.pngData())
        try data.write(to: url)
        return url
    }

    private static func longProse(wordTarget: Int) -> String {
        var out = "# Long Document\n\n"
        let paragraph = "The quick brown fox jumps over the lazy dog while writing clear prose with **bold** and *italic* emphasis. "
        var words = 2
        var section = 1
        while words < wordTarget {
            out += "## Section \(section)\n\n"
            for _ in 0..<4 {
                out += paragraph + paragraph + "\n\n"
                words += 36
            }
            section += 1
        }
        return out
    }

    private static func richDocument() -> String {
        var out = "# Rich Document\n\n"
        for i in 1...4 {
            out += """
            ## Block Group \(i)

            | Name | Value | Notes |
            | --- | --- | --- |
            | Alpha | 100 | First row |
            | Beta | 200 | Second row |

            Paragraph right after table \(i).

            ![Sample](sample.png)

            ```swift
            struct Item\(i) {
                let id: Int
                func compute() -> Int { id * 2 }
            }
            ```

            """
        }
        out += "\nParagraph right after table\n"
        return out
    }
}
