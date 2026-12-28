//
//  TypingProfiler.swift
//  Swash
//
//  Lightweight main-thread counters and timing accumulators for iPad typing-path profiling.
//

import Foundation

@MainActor
enum TypingProfiler {
    static var enabled = false

    static var highlightParseCount = 0
    static var activeFormatsParseCount = 0
    static var tableHostCreateCount = 0
    static var imageAttachmentCreateCount = 0
    static var documentPropertiesApplyCount = 0
    static var updateUIViewRawScanCount = 0

    static var textViewDidChangeMs: Double = 0
    static var updateUIViewMs: Double = 0
    static var highlightIncrementallyMs: Double = 0
    static var highlightParseMs: Double = 0
    static var highlightStylerMs: Double = 0
    static var collapseAttachmentsMs: Double = 0
    static var copyToStorageMs: Double = 0
    static var finishStylingMs: Double = 0
    static var refreshFormattingBarMs: Double = 0
    static var layoutTableViewsMs: Double = 0
    static var layoutCodeBadgeButtonsMs: Double = 0
    static var documentShareBridgeMs: Double = 0
    static var unreadableFolderURLMs: Double = 0
    static var titleSuggestionMs: Double = 0

    static func reset() {
        highlightParseCount = 0
        activeFormatsParseCount = 0
        tableHostCreateCount = 0
        imageAttachmentCreateCount = 0
        documentPropertiesApplyCount = 0
        updateUIViewRawScanCount = 0

        textViewDidChangeMs = 0
        updateUIViewMs = 0
        highlightIncrementallyMs = 0
        highlightParseMs = 0
        highlightStylerMs = 0
        collapseAttachmentsMs = 0
        copyToStorageMs = 0
        finishStylingMs = 0
        refreshFormattingBarMs = 0
        layoutTableViewsMs = 0
        layoutCodeBadgeButtonsMs = 0
        documentShareBridgeMs = 0
        unreadableFolderURLMs = 0
        titleSuggestionMs = 0
    }

    @inline(__always)
    static func measure(_ accumulator: inout Double, _ body: () -> Void) {
        guard enabled else {
            body()
            return
        }
        let start = CFAbsoluteTimeGetCurrent()
        body()
        accumulator += (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    }
}
