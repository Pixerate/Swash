//
//  StyledTextView.swift
//  Swash
//
//  The iOS and iPadOS Edit Text editor: Markdown edited in place with its syntax hidden, styled by
//  the shared MarkdownEditorStyler. It mirrors the AST path of the macOS SwashTextView: the text
//  storage holds the raw Markdown except that tables and images are collapsed into attachments
//  (GOTCHAS #9), and edits restyle only the blocks they touch (GOTCHAS #20).
//

#if os(iOS)
import SwiftUI
import UIKit
import PixerateMarkdown

struct StyledTextView: UIViewRepresentable {
    @Binding var text: String
    let controller: IOSEditorController
    var flavor: MarkdownFlavor
    var baseURL: URL?
    var formattingEnabled: Bool = true
    /// Space under the navigation bar and banner (see `UIScrollView.setTopBarInset`).
    var topInset: CGFloat = 0
    /// Focus mode, typewriter scrolling and distraction-free readable column.
    var writingOptions = WritingOptions()
    /// Font, size (already adjusted for Dynamic Type), line width and theme (GOTCHAS #43).
    var typography = EditorTypography()
    /// A change makes the next rebuild start a new text view instead of taking the kept one back
    /// (folder access granted: images need loading afresh).
    var reuseKey: AnyHashable? = nil

    func makeUIView(context: Context) -> StyledUITextView {
        let retainer = context.coordinator.retainer
        if let textView = retainer.keptTextView {
            // The same editor in a new container (#65)
            updateUIView(textView, context: context)
            retainer.reattached(textView)
            return textView
        }
        let storage = NSTextStorage()
        let layoutManager = StyledLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = StyledUITextView(frame: .zero, textContainer: container)
        retainer.keep(textView, key: reuseKey)
        textView.coordinator = context.coordinator
        textView.delegate = context.coordinator
        textView.backgroundColor = typography.theme.background ?? .systemBackground
        textView.textContainerInset = UIEdgeInsets(top: 20, left: 14, bottom: 20, right: 14)
        context.coordinator.lastTypography = typography
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.dataDetectorTypes = []
        textView.typingAttributes = context.coordinator.baseAttributes
        textView.text = text
        textView.typingAttributes = context.coordinator.baseAttributes
        controller.attach(textView)
        textView.flavor = flavor
        textView.baseURL = baseURL
        textView.applyActivity(formattingEnabled: formattingEnabled)
        context.coordinator.textView = textView
        context.coordinator.installWritingPartner(in: textView)
        context.coordinator.applyWritingOptions(writingOptions, in: textView)
        context.coordinator.scheduleFullRestyle()
        textView.setTopBarInset(topInset)
        return textView
    }

    func updateUIView(_ textView: StyledUITextView, context: Context) {
        let updateStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
        defer {
            if TypingProfiler.enabled {
                TypingProfiler.updateUIViewMs += (CFAbsoluteTimeGetCurrent() - updateStart) * 1000.0
            }
        }
        let coordinator = context.coordinator
        coordinator.parent = self
        textView.flavor = flavor
        textView.baseURL = baseURL
        controller.attach(textView)
        textView.applyActivity(formattingEnabled: formattingEnabled)
        textView.setTopBarInset(topInset)
        coordinator.isUpdatingFromSwiftUI = true
        defer { coordinator.isUpdatingFromSwiftUI = false }

        if coordinator.lastBaseURL != nil, coordinator.lastBaseURL != baseURL {
            coordinator.writingPartner.documentDidChange()
            if textView.window != nil {
                coordinator.writingPartner.prewarmBandleaderIfNeeded(in: coordinator.partnerHost)
            }
        }
        if TypingProfiler.enabled { TypingProfiler.updateUIViewRawScanCount += 1 }
        let current = swashRawMarkdown(from: textView.textStorage)
        if coordinator.lastStyledText != text, current != text {
            // External change (revert, another window, flavour conversion)
            let offset = textView.contentOffset
            textView.textStorage.setAttributedString(NSAttributedString(string: text, attributes: context.coordinator.baseAttributes))
            coordinator.invalidateOffsetMap()
            textView.contentOffset = offset
            coordinator.scheduleFullRestyle()
        } else if coordinator.lastFlavor != flavor || coordinator.lastBaseURL != baseURL {
            coordinator.scheduleFullRestyle()
        }
        if coordinator.lastTypography != typography {
            coordinator.lastTypography = typography
            coordinator.applyTypography(in: textView)
        }
        if !coordinator.insertAffordanceIsAvailable {
            coordinator.cancelInsertAffordanceTimer()
            textView.hideInsertAffordance(animated: false)
        }
        coordinator.applyWritingOptions(writingOptions, in: textView)
    }

    /// Fill the space offered: a text view's own fitting size is its whole content height, which
    /// would stop it scrolling.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StyledUITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The document's Edit Text editor comes back to the same coordinator and text view when
    /// SwiftUI rebuilds it (see `IOSEditorController.retainedEditor`).
    func makeCoordinator() -> Coordinator {
        if let coordinator = controller.retainedEditor(Coordinator.self),
           coordinator.retainer.canReuse(showing: text, key: reuseKey, current: { swashRawMarkdown(from: $0.textStorage) }) {
            coordinator.parent = self
            return coordinator
        }
        let coordinator = Coordinator(self)
        controller.retainEditor(coordinator)
        return coordinator
    }

    static func dismantleUIView(_ textView: StyledUITextView, coordinator: Coordinator) {
        coordinator.parent.controller.detach(textView)
        coordinator.retainer.dismantled(textView)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: StyledTextView
        weak var textView: StyledUITextView?
        let retainer = EditorViewRetainer<StyledUITextView>()
        var isUpdatingFromSwiftUI = false
        private var isHighlighting = false

        var lastStyledText: String?
        var lastFlavor: MarkdownFlavor?
        var lastBaseURL: URL?
        var lastTypography = EditorTypography()
        var lastWritingOptions = WritingOptions()
        /// Typewriter scrolling doesn't centre the caret as the document enters writing, so the
        /// text stays where it was read (READING_AND_WRITING_PLAN.md section 3, item 2): centring
        /// waits for the first edit or caret move after entering (`holdCaretCentringForEntry`).
        private(set) var isCaretCentringHeld = false
        /// Whether a selection change releases the hold: not until the trigger that entered writing
        /// (a tap placing its caret) has finished.
        private var isCaretCentringHoldArmed = false
        /// The first centring after the hold is released scrolls smoothly rather than snapping.
        private var animatesNextCentring = false
        /// The view's height when the insets were last applied; nil before the first, 0 before layout.
        private var insetsAppliedAtHeight: CGFloat?

        private var cachedOffsetMap: AttachmentOffsetMap?
        private var cachedParsedDocument: (text: String, flavor: MarkdownFlavor, document: MarkdownDocument)?
        /// The writing partner (#109): the Mac's session, with this editor as its host.
        let writingPartner = WritingPartnerSession()
        private(set) var partnerHost: IOSWritingPartnerHost?
        /// Raw-markdown selection to restore after the next styling pass.
        private var pendingRawSelection: NSRange?
        private var editGeneration = 0
        private var highlightedGeneration = -1
        /// An edit is waiting for its styling pass, which runs on a later main-queue turn (read by the
        /// iOS editor tests, which wait for it rather than for a fixed time).
        var isRestylePending: Bool { highlightedGeneration < editGeneration }
        /// Caret position before the latest selection change, to tell arrow steps from jumps.
        private var lastSelection = NSRange(location: 0, length: 0)

        var baseFont: UIFont { parent.typography.font(ofSize: parent.typography.textSize * MarkdownEditorStyler.fontScale) }
        var baseAttributes: [NSAttributedString.Key: Any] { [.font: baseFont, .foregroundColor: UIColor.label] }

        init(_ parent: StyledTextView) {
            self.parent = parent
            super.init()
            // The partner follows this document's own mode (GOTCHAS #208)
            writingPartner.document = { [weak self] in self?.parent.controller.activity }
        }

        /// Nonisolated: an isolated deinit crashes on the iOS Simulator (GOTCHAS #103).
        nonisolated deinit {
            NotificationCenter.default.removeObserver(self)
        }

        // MARK: Storage ↔ raw offsets

        func invalidateOffsetMap() {
            cachedOffsetMap = nil
        }

        func offsetMap(for textView: UITextView) -> AttachmentOffsetMap {
            if let map = cachedOffsetMap { return map }
            let map = AttachmentOffsetMap(storage: textView.textStorage)
            cachedOffsetMap = map
            return map
        }

        func rawRange(forStorage range: NSRange, in textView: UITextView) -> NSRange {
            offsetMap(for: textView).rawRange(forStorage: range)
        }

        func storageRange(forRaw range: NSRange, in textView: UITextView) -> NSRange {
            let length = textView.textStorage.length
            let mapped = offsetMap(for: textView).storageRange(forRaw: range)
            let start = min(max(0, mapped.location), length)
            return NSRange(location: start, length: min(mapped.length, length - start))
        }

        func setMarkdownSelection(_ rawSelection: NSRange, in textView: StyledUITextView) {
            if forceFullRestyle || isRestylePending {
                pendingRawSelection = rawSelection
            }
            textView.selectedRange = storageRange(forRaw: rawSelection, in: textView)
        }

        // MARK: Writing partner

        func installWritingPartner(in textView: StyledUITextView) {
            let host = IOSWritingPartnerHost(textView: textView, isStyled: true)
            host.rawText = { [weak textView] in textView.map { swashRawMarkdown(from: $0.textStorage) } ?? "" }
            host.rawRange = { [weak self, weak textView] range in
                guard let self, let textView else { return range }
                return self.rawRange(forStorage: range, in: textView)
            }
            host.storageRange = { [weak self, weak textView] range in
                guard let self, let textView else { return range }
                return self.storageRange(forRaw: range, in: textView)
            }
            host.apply = { [weak self, weak textView] text, selection, actionName in
                guard let self, let textView else { return }
                self.applyEdit(in: textView, newRawText: text, rawSelection: selection, actionName: actionName)
            }
            host.flavor = { [weak self] in self?.parent.flavor ?? .github }
            host.cachedDocument = { [weak self, weak textView] text in
                if let doc = self?.cachedDocument(for: text) { return doc }
                let flavor = self?.parent.flavor ?? textView?.flavor ?? .github
                return textView?.cachedDocument(for: text, flavor: flavor)
            }
            partnerHost = host
            textView.writingPartner = writingPartner
            textView.writingPartnerHost = host
            if textView.window != nil {
                writingPartner.prewarmBandleaderIfNeeded(in: host)
            }
        }

        private func cachedDocument(for text: String) -> MarkdownDocument? {
            let flavor = parent.flavor
            if let cached = cachedParsedDocument, cached.flavor == flavor, cached.text == text {
                return cached.document
            }
            return textView?.cachedDocument(for: text, flavor: flavor)
        }

        /// The person's change landed (not Swash's own edits, nor the partner's).
        private func partnerDidChange(_ textView: StyledUITextView) {
            guard let host = partnerHost, !host.isApplyingPartnerEdit else { return }
            writingPartner.didChange(in: host)
        }

        /// After a size change: the partner's drawing, and its open choices, follow the text.
        func refreshPartnerLayout() {
            refreshPartnerDrawing()
            if let host = partnerHost { writingPartner.relayoutChoices(in: host) }
        }

        /// Restyling moves the text: the partner's underlines, marks and cursor follow it.
        func refreshPartnerDrawing() {
            guard let host = partnerHost, let overlay = host.existingOverlay else { return }
            if !writingPartner.suggestions.isEmpty { writingPartner.refreshSuggestions(in: host) }
            if !writingPartner.marks.isEmpty { writingPartner.refreshMarks(in: host) }
            overlay.renderPartner()
        }

        // MARK: Edits

        /// Applies a whole-document rewrite as the smallest equivalent storage edit (one undo step),
        /// then restyles and selects `rawSelection`.
        func applyEdit(in textView: StyledUITextView, newRawText: String, rawSelection: NSRange?, actionName: String) {
            let storage = textView.textStorage
            let oldRaw = swashRawMarkdown(from: storage) as NSString
            let newRaw = newRawText as NSString
            guard oldRaw != newRaw else {
                if let selection = rawSelection { textView.selectedRange = storageRange(forRaw: selection, in: textView) }
                return
            }
            // Common prefix / suffix in UTF-16 units, never splitting a surrogate pair
            let minLength = min(oldRaw.length, newRaw.length)
            var prefix = 0
            while prefix < minLength && oldRaw.character(at: prefix) == newRaw.character(at: prefix) { prefix += 1 }
            if prefix > 0 && CFStringIsSurrogateHighCharacter(oldRaw.character(at: prefix - 1)) { prefix -= 1 }
            var suffix = 0
            while suffix < minLength - prefix &&
                  oldRaw.character(at: oldRaw.length - 1 - suffix) == newRaw.character(at: newRaw.length - 1 - suffix) { suffix += 1 }
            if suffix > 0 && CFStringIsSurrogateLowCharacter(oldRaw.character(at: oldRaw.length - suffix)) { suffix -= 1 }

            let changedRaw = NSRange(location: prefix, length: oldRaw.length - prefix - suffix)
            let map = offsetMap(for: textView)
            // Attachments touched by the edit are replaced whole, by their (new) raw source
            let storageTarget = map.storageRange(forRaw: changedRaw)
            let expandedRaw = map.rawRange(forStorage: storageTarget)
            let delta = newRaw.length - oldRaw.length
            let replacement = newRaw.substring(with: NSRange(location: expandedRaw.location, length: expandedRaw.length + delta))

            textView.replaceUndoably(storageTarget, with: replacement, actionName: actionName)
            cachedOffsetMap = nil
            // Hidden, not cancelled: the styling pass below schedules it again if the caret ends on an empty line
            textView.hideInsertAffordance(animated: false)
            parent.text = swashRawMarkdown(from: storage)
            editGeneration += 1
            pendingRawSelection = rawSelection
            highlight(in: textView)
        }

        /// Find's replacements landed in the storage (`MarkdownEditingTextView.replaceFoundRanges`):
        /// update the document and restyle, keeping the caret after the last one.
        func didReplaceFoundText(in textView: StyledUITextView) {
            cachedOffsetMap = nil
            parent.text = swashRawMarkdown(from: textView.textStorage)
            editGeneration += 1
            pendingRawSelection = rawRange(forStorage: textView.selectedRange, in: textView)
            highlight(in: textView)
        }

        /// Runs a structural editing command on the raw Markdown; false falls back to the default key behaviour.
        private func applyStructuralEdit(in textView: StyledUITextView, actionName: String, storageSelection: NSRange? = nil,
                                         _ command: (String, NSRange) -> MarkdownEdit?) -> Bool {
            let raw = swashRawMarkdown(from: textView.textStorage)
            let selection = rawRange(forStorage: storageSelection ?? textView.selectedRange, in: textView)
            guard let edit = command(raw, selection) else { return false }
            if !isUpdatingFromSwiftUI, !textView.isWritingToolsActive, let host = partnerHost {
                let diff = IOSWritingPartnerHost.rawDiff(from: raw, to: edit.text)
                writingPartner.willType(diff.replacement, inRaw: diff.range, host: host)
            }
            // Its own undo step: merged into the keyboard's open typing group, one Undo would take
            // back the keystrokes before it too (Return, a Backspace that unformats)
            textView.breakUndoCoalescing()
            applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: actionName)
            textView.breakUndoCoalescing()
            return true
        }

        /// Toggles `[ ]` ↔ `[x]` for the task marker at `markerRange` (storage offsets).
        func toggleTask(markerRange: NSRange, in textView: StyledUITextView) {
            let raw = swashRawMarkdown(from: textView.textStorage) as NSString
            let rawMarker = rawRange(forStorage: markerRange, in: textView)
            guard NSMaxRange(rawMarker) <= raw.length else { return }
            let markerText = raw.substring(with: rawMarker) as NSString
            let box = markerText.range(of: "\\[[ xX]\\]", options: .regularExpression)
            guard box.location != NSNotFound else { return }
            let checked = markerText.substring(with: NSRange(location: box.location + 1, length: 1)) != " "
            let absolute = NSRange(location: rawMarker.location + box.location + 1, length: 1)
            let updated = raw.replacingCharacters(in: absolute, with: checked ? " " : "x")
            let selection = rawRange(forStorage: textView.selectedRange, in: textView)
            applyEdit(in: textView, newRawText: updated, rawSelection: selection, actionName: checked ? "Uncheck To-do" : "Check To-do")
        }

        /// Replaces the "/" typed at `slashLocation` (raw) with the chosen block.
        func insertBlock(_ kind: MarkdownEditingCommands.BlockInsert, slashLocation: Int, in textView: StyledUITextView) {
            let raw = swashRawMarkdown(from: textView.textStorage)
            guard let edit = MarkdownEditingCommands.insertBlock(kind, text: raw, slashLocation: slashLocation) else { return }
            applyEdit(in: textView, newRawText: edit.text, rawSelection: edit.selection, actionName: kind.title)
        }

        /// Sets (or clears) the language of the fenced code block whose badge is at `location` (storage).
        func setCodeLanguage(_ language: String?, atStorageLocation location: Int, in textView: StyledUITextView) {
            let raw = swashRawMarkdown(from: textView.textStorage)
            let rawLocation = rawRange(forStorage: NSRange(location: location, length: 0), in: textView).location
            guard let edit = MarkdownEditingCommands.setCodeLanguage(language, text: raw, location: rawLocation) else { return }
            let selection = rawRange(forStorage: textView.selectedRange, in: textView)
            let delta = (edit.text as NSString).length - (raw as NSString).length
            let kept = selection.location > rawLocation ? NSRange(location: selection.location + delta, length: selection.length) : selection
            applyEdit(in: textView, newRawText: edit.text, rawSelection: kept, actionName: "Code Language")
        }

        /// Replaces the selection with `markdown` (one undoable edit) and puts the caret after it
        /// (or selects `rawSelection` when given).
        func replaceSelection(with markdown: String, rawSelection: NSRange? = nil, in textView: StyledUITextView, actionName: String) {
            let raw = swashRawMarkdown(from: textView.textStorage) as NSString
            let selection = rawRange(forStorage: textView.selectedRange, in: textView)
            guard NSMaxRange(selection) <= raw.length else { return }
            let updated = raw.replacingCharacters(in: selection, with: markdown)
            let targetSelection = rawSelection ?? NSRange(location: selection.location + (markdown as NSString).length, length: 0)
            let notifyPartner = !isUpdatingFromSwiftUI && !textView.isWritingToolsActive
            if notifyPartner, let host = partnerHost {
                writingPartner.isPasting = (actionName == "Paste")
                defer { writingPartner.isPasting = false }
                writingPartner.willType(markdown, inRaw: selection, host: host)
            }
            applyEdit(in: textView, newRawText: updated, rawSelection: targetSelection, actionName: actionName)
            if notifyPartner {
                partnerDidChange(textView)
            }
        }

        /// Wraps the current selection in `open`/`close` (or inserts `open + close` with the caret
        /// inside when the selection is empty) as one undoable edit.
        func pairSelection(open: String, close: String, in textView: StyledUITextView, actionName: String) {
            let raw = swashRawMarkdown(from: textView.textStorage) as NSString
            let selection = rawRange(forStorage: textView.selectedRange, in: textView)
            guard NSMaxRange(selection) <= raw.length else { return }
            let selected = selection.length > 0 ? raw.substring(with: selection) : ""
            let wrapped = open + selected + close
            let openLength = (open as NSString).length
            let innerSelection = NSRange(location: selection.location + openLength, length: selection.length)
            replaceSelection(with: wrapped, rawSelection: innerSelection, in: textView, actionName: actionName)
        }

        // MARK: UITextViewDelegate

        /// Only the person's own scrolling hides the insert affordance: UIKit also scrolls to keep the
        /// caret in view and to restore the offset after a styling pass, and those shouldn't.
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView.isDragging || scrollView.isDecelerating else { return }
            textView?.hideInsertAffordance(animated: false)
            cancelInsertAffordanceTimer()
        }

        func textViewDidChange(_ textView: UITextView) {
            let changeStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            defer {
                if TypingProfiler.enabled {
                    TypingProfiler.textViewDidChangeMs += (CFAbsoluteTimeGetCurrent() - changeStart) * 1000.0
                }
            }
            guard let textView = textView as? StyledUITextView else { return }
            // Hidden, not cancelled: Return's selection change has just scheduled it for the new empty line
            textView.hideInsertAffordance(animated: false)
            cachedOffsetMap = nil
            textView.setNeedsOverlayLayout()
            guard !isUpdatingFromSwiftUI, !isHighlighting else { return }
            parent.text = swashRawMarkdown(from: textView.textStorage)
            if !textView.isApplyingEdit { partnerDidChange(textView) }
            editGeneration += 1
            let generation = editGeneration
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self = self, let textView = textView else { return }
                // Skip if a synchronous pass (a formatting edit) already styled this revision
                guard self.highlightedGeneration < generation else { return }
                self.highlight(in: textView)
            }
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            // UIKit's smart punctuation mustn't rewrite Swash's own edits (GOTCHAS #126)
            if let editing = textView as? MarkdownEditingTextView, !editing.isOwnEditChange(range, replacement: replacement) { return false }
            if let styled = textView as? StyledUITextView {
                cancelInsertAffordanceTimer()
                styled.hideInsertAffordance(animated: false)
            }
            guard let textView = textView as? StyledUITextView, !textView.isApplyingEdit, !isHighlighting,
                  textView.markedTextRange == nil else { return true }
            textView.dismissBlockMenu()
            if replacement == "\n", range.length == 0 {
                // At the start of a line that opens with hidden `**`, split before the marker (HiddenMarkerCaret)
                let storage = textView.textStorage
                let storageSelection = HiddenMarkerCaret.beforeHiddenInlineOpener(textView.selectedRange, in: storage.string as NSString) {
                    isHiddenCharacter($0, in: storage)
                }
                let moved = storageSelection != textView.selectedRange
                let handled = applyStructuralEdit(in: textView, actionName: "New Line", storageSelection: storageSelection) { raw, selection in
                    // A plain line gets no structural edit, so insert the newline here when the caret moved
                    MarkdownEditingCommands.newline(text: raw, selection: selection, document: cachedDocument(for: raw))
                        ?? (moved ? HiddenMarkerCaret.newline(in: raw, at: selection) : nil)
                }
                if handled {
                    partnerDidChange(textView)
                    return false
                }
            }
            if replacement.isEmpty, range.length == 1, textView.selectedRange.length == 0 {
                let handled = applyStructuralEdit(in: textView, actionName: "Delete") {
                    MarkdownEditingCommands.backspace(text: $0, selection: $1, markersHidden: true, document: cachedDocument(for: $0))
                }
                if handled {
                    partnerDidChange(textView)
                    return false
                }
            }
            // `-[]` + space → `- [ ] `, text after a bare `- [ ]`, and ``` → a closed code block (TypingShortcuts)
            if range.length == 0, !isUpdatingFromSwiftUI,
               TypingShortcuts.mayApply(typing: replacement, before: range.location, in: textView.textStorage.string as NSString) {
                let handled = applyStructuralEdit(in: textView, actionName: "Typing", storageSelection: range) {
                    TypingShortcuts.edit(typing: replacement, text: $0, selection: $1)
                }
                if handled {
                    partnerDidChange(textView)
                    return false
                }
            }
            // The person's own typing, for the writing partner (GOTCHAS #78): not SwiftUI updates or Writing Tools
            if !isUpdatingFromSwiftUI, !textView.isWritingToolsActive, let host = partnerHost {
                writingPartner.willType(replacement, inRaw: rawRange(forStorage: range, in: textView), host: host)
            }
            if replacement == "/", range.length == 0 {
                let raw = swashRawMarkdown(from: textView.textStorage)
                let rawLocation = rawRange(forStorage: range, in: textView).location
                if MarkdownEditingCommands.isBlockMenuTrigger(text: raw, location: rawLocation) {
                    DispatchQueue.main.async { [weak self, weak textView] in
                        guard let self = self, let textView = textView else { return }
                        textView.presentBlockMenu { [weak self, weak textView] kind in
                            guard let self = self, let textView = textView else { return }
                            self.insertBlock(kind, slashLocation: rawLocation, in: textView)
                        }
                    }
                }
                return true
            }
            return true
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            cancelInsertAffordanceTimer()
            if let styled = textView as? StyledUITextView {
                styled.hideInsertAffordance(animated: false)
            }
            guard !isHighlighting, !isUpdatingFromSwiftUI else {
                lastSelection = textView.selectedRange
                return
            }
            let snapped = snappedSelection(from: lastSelection, to: textView.selectedRange, in: textView.textStorage)
            if snapped != lastSelection, snapped.location != lastSelection.location + 1 {
                (textView as? StyledUITextView)?.dismissBlockMenu()
            }
            lastSelection = snapped
            if snapped != textView.selectedRange {
                textView.selectedRange = snapped
            }
            sanitizeTypingAttributes(textView)
            if let styled = textView as? StyledUITextView {
                releaseCaretCentringHold()
                applyFocus(in: styled)
                centerCaret(in: styled)
                if !isRestylePending {
                    styled.refreshFormattingBarState()
                }
                // The Formatting voice tidies a block once the caret has left it (#113)
                if !styled.isApplyingEdit, let host = partnerHost, !host.isApplyingPartnerEdit {
                    writingPartner.selectionDidChange(in: host)
                }
                scheduleInsertAffordanceTimer(in: styled)
                if revealedRichBlock != nil {
                    // After the edit that moved it has been styled
                    DispatchQueue.main.async { [weak self, weak styled] in
                        guard let self, let styled else { return }
                        self.collapseLeftRichBlock(in: styled)
                    }
                }
            }
        }

        /// The display-maths or Mermaid block showing its source because the caret was in it (see
        /// `MarkdownEditorStyler.editingSelection`).
        private var revealedRichBlock: (range: NSRange, closed: Bool)?

        /// Restyles the display-maths or Mermaid block showing its source once the selection has left
        /// it, so it collapses into its rendering again.
        private func collapseLeftRichBlock(in textView: StyledUITextView) {
            guard let revealed = revealedRichBlock, !isHighlighting, lastStyledText != nil else { return }
            let selection = rawRange(forStorage: textView.selectedRange, in: textView)
            guard !MarkdownEditorStyler.selection(selection, isInsideRichBlock: revealed.range, closed: revealed.closed) else { return }
            revealedRichBlock = nil
            restyleBlock(atRaw: revealed.range.location, in: textView)
        }

        /// Opens the collapsed display-maths or Mermaid block at `location` (storage) for editing: its
        /// source shows, with the caret on its first line and the rendering below. Returns false when
        /// there is no such block there.
        @discardableResult
        func revealRichBlock(atStorage location: Int, in textView: StyledUITextView) -> Bool {
            let storage = textView.textStorage
            guard textView.isEditable, !isHighlighting, lastStyledText != nil, location < storage.length,
                  let attachment = storage.attribute(.attachment, at: location, effectiveRange: nil) as? ImageTextAttachment,
                  let offset = MarkdownEditorStyler.editingCaretOffset(inRichBlock: attachment.rawMarkdown, alt: attachment.alt) else { return false }
            let start = rawRange(forStorage: NSRange(location: location, length: 0), in: textView).location
            pendingRawSelection = NSRange(location: start + offset, length: 0)
            restyleBlock(atRaw: start, in: textView)
            return true
        }

        /// Restyles the top-level block holding raw offset `location`, though its text hasn't changed.
        private func restyleBlock(atRaw location: Int, in textView: StyledUITextView) {
            if var blocks = lastBlocks, let index = blocks.firstIndex(where: { NSLocationInRange(location, $0.range) }) {
                blocks[index].source = "\u{0}" + blocks[index].source
                lastBlocks = blocks
            } else {
                forceFullRestyle = true
            }
            highlight(in: textView)
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let menu = (textView as? MarkdownEditingTextView)?.editMenu(for: range, suggestedActions: suggestedActions)
            // A selection holding an image, diagram or formula can open it full screen
            guard let styled = textView as? StyledUITextView, let attachment = styled.viewableAttachment(in: range) else { return menu }
            let view = UIAction(title: "View Full Screen", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { [weak styled] _ in
                styled?.presentViewer(for: attachment)
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: [view])] + (menu?.children ?? suggestedActions))
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            // Links are edited here, not followed; the edit menu offers them instead
            // Images and diagrams open in the full-screen viewer, by the editor's own tap
            if case .textAttachment = textItem.content { return nil }
            return textView.isFirstResponder ? nil : defaultAction
        }

        /// While editing, a tap on a link places the caret like any other text, so the edit menu's
        /// Open Link is what the user gets. Without this, UIKit still shows the system link menu
        /// even though the primary action is removed (#82).
        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            textView.isFirstResponder ? nil : UITextItem.MenuConfiguration(menu: defaultMenu)
        }

        // MARK: - Insert Affordance Timer
        private var insertAffordanceTimer: Timer?

        func cancelInsertAffordanceTimer() {
            insertAffordanceTimer?.invalidate()
            insertAffordanceTimer = nil
        }

        /// The idle delay before the insert affordance appears on an empty line.
        static let insertAffordanceDelay: TimeInterval = 0.75

        func scheduleInsertAffordanceTimer(in textView: StyledUITextView) {
            cancelInsertAffordanceTimer()
            guard insertAffordanceIsAvailable else { return }
            guard textView.isFirstResponder, !textView.isShowingInsertPanel else { return }
            guard textView.selectedRange.length == 0 else { return }
            guard isCaretOnEmptyLine(in: textView) else { return }

            insertAffordanceTimer = Timer.scheduledTimer(withTimeInterval: Self.insertAffordanceDelay, repeats: false) { [weak self, weak textView] _ in
                guard let self = self, let textView = textView else { return }
                self.showInsertAffordanceIfEligible(in: textView)
            }
        }

        func isCaretOnEmptyLine(in textView: StyledUITextView) -> Bool {
            let storage = textView.textStorage
            let selectedRange = textView.selectedRange
            guard selectedRange.length == 0 else { return false }
            let location = selectedRange.location
            guard location <= storage.length else { return false }

            let nsString = storage.string as NSString
            let lineRange = nsString.lineRange(for: NSRange(location: location, length: 0))
            let lineText = nsString.substring(with: lineRange)
            let trimmed = lineText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
        }

        /// Whether the affordance can appear at all: formatting is on (not distraction-free), the
        /// document is being written and the flavour has blocks to insert (Slack mrkdwn has none of them).
        /// There's no setting to turn it off (#385).
        var insertAffordanceIsAvailable: Bool {
            parent.formattingEnabled && parent.controller.isWriting && parent.flavor != .slack
        }

        /// Whether the empty line at the caret takes a new block: not a blank line inside fenced or
        /// indented code, a `$$` math block (a code block with info "math") or the front matter.
        /// Parses the document, so it runs only when the timer fires (GOTCHAS #12).
        func isInsertableEmptyLine(in textView: StyledUITextView) -> Bool {
            let raw = swashRawMarkdown(from: textView.textStorage)
            let location = rawRange(forStorage: textView.selectedRange, in: textView).location
            let document = MarkdownDocument.parse(raw, flavor: parent.flavor)
            let caret = NSRange(location: location, length: 0)
            if MarkdownFormatting(text: raw, document: document).codeBlock(containing: caret) != nil { return false }
            if let first = document.root.children.first, case .frontMatter = first.kind,
               location <= NSMaxRange(first.range) { return false }
            return true
        }

        func showInsertAffordanceIfEligible(in textView: StyledUITextView) {
            guard insertAffordanceIsAvailable else { return }
            guard textView.isFirstResponder, !textView.isShowingInsertPanel else { return }
            guard textView.selectedRange.length == 0 else { return }
            guard isCaretOnEmptyLine(in: textView) else { return }
            guard isInsertableEmptyLine(in: textView) else { return }
            guard let selectedTextRange = textView.selectedTextRange else { return }

            let caret = textView.caretRect(for: selectedTextRange.start)
            guard !caret.isNull, !caret.isInfinite else { return }
            textView.showInsertAffordance(at: caret)
        }

        // MARK: Caret atomicity

        /// True when the character at `index` is a hidden syntax marker (collapsed font or clear colour).
        private func isHiddenCharacter(_ index: Int, in storage: NSTextStorage) -> Bool {
            guard index >= 0, index < storage.length else { return false }
            if storage.attribute(.attachment, at: index, effectiveRange: nil) != nil { return false }
            if let font = storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont, font.pointSize < 1 { return true }
            if let color = storage.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor, color == .clear { return true }
            return false
        }

        /// Keeps the caret off hidden markers, as the macOS editor does: arrow steps skip a hidden run
        /// plus one visible character, and a caret placed in a line's hidden prefix moves to the content.
        private func snappedSelection(from oldRange: NSRange, to newRange: NSRange, in storage: NSTextStorage) -> NSRange {
            guard newRange.length == 0, oldRange.length == 0 else { return newRange }
            let length = storage.length
            let ns = storage.string as NSString
            let old = oldRange.location
            let proposed = newRange.location

            func snapForward(_ position: Int) -> Int {
                var i = position
                while i < length && isHiddenCharacter(i, in: storage) &&
                      (i == 0 || ns.character(at: i - 1) == 0x0A || isHiddenCharacter(i - 1, in: storage)) {
                    i += 1
                }
                return i
            }

            if proposed == old + 1 {
                var i = old
                if isHiddenCharacter(old, in: storage) {
                    while i < length && isHiddenCharacter(i, in: storage) { i += 1 }
                    if i < length { i += 1 }
                } else {
                    i = proposed
                }
                return NSRange(location: snapForward(min(i, length)), length: 0)
            }
            if proposed == old - 1, old > 0, isHiddenCharacter(old - 1, in: storage) {
                var i = old
                while i > 0 && isHiddenCharacter(i - 1, in: storage) { i -= 1 }
                if i > 0 { i -= 1 }
                return NSRange(location: max(0, i), length: 0)
            }
            if proposed != old - 1 {
                return NSRange(location: snapForward(proposed), length: 0)
            }
            return newRange
        }

        /// Typing next to a hidden marker must not inherit its collapsed font or clear colour.
        private func sanitizeTypingAttributes(_ textView: UITextView) {
            let attributes = textView.typingAttributes
            let hidden = (attributes[.font] as? UIFont).map { $0.pointSize < 1 } == true
                || (attributes[.foregroundColor] as? UIColor) == .clear
                || attributes[.hiddenMarkerFont] != nil || attributes[.hiddenMarkerColor] != nil
            if hidden {
                textView.typingAttributes = EditorTypingAttributes.sanitized(attributes, fallbackFont: baseFont, fallbackColor: UIColor.label)
            }
        }

        /// After a styling pass, text typed at an empty selection takes the restyled font and colour
        /// at the caret (a heading's size), not the plain body font it then grows out of on the next pass.
        func typingAttributesAfterStyling(in textView: UITextView) -> [NSAttributedString.Key: Any] {
            var attributes = baseAttributes
            guard textView.selectedRange.length == 0, textView.markedTextRange == nil,
                  let style = EditorTypingAttributes.typingStyle(at: textView.selectedRange.location, in: textView.textStorage,
                                                                 fallbackFont: baseFont, fallbackColor: UIColor.label) else { return attributes }
            attributes[.font] = style.font
            attributes[.foregroundColor] = style.color
            return attributes
        }

        // MARK: Styling

        /// Requests a full pass on the next run loop (after SwiftUI finishes updating).
        func scheduleFullRestyle() {
            forceFullRestyle = true
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let textView = self.textView else { return }
                self.highlight(in: textView)
            }
        }

        /// Top-level blocks of the last styling pass, for incremental restyling.
        private var lastBlocks: [(source: String, range: NSRange, isDefinition: Bool)]?
        private var lastRawLength = 0
        /// Set whenever the storage was replaced or styling inputs changed; the next pass is a full one.
        var forceFullRestyle = true
        /// Styling passes so far, by kind (read by the iOS editor tests).
        private(set) var fullPassCount = 0
        private(set) var incrementalPassCount = 0

        private static func blockSummaries(_ document: MarkdownDocument, raw: NSString) -> [(source: String, range: NSRange, isDefinition: Bool)] {
            document.root.children.map { block in
                let isDefinition: Bool
                switch block.kind {
                case .linkReferenceDefinition, .footnoteDefinition: isDefinition = true
                default: isDefinition = false
                }
                return (raw.substring(with: block.range), block.range, isDefinition)
            }
        }

        func highlight(in textView: StyledUITextView) {
            textView.hideInsertAffordance(animated: false)
            guard !isHighlighting else { return }
            defer {
                refreshPartnerDrawing()
                // The pass restores the selection while `isHighlighting`, which the selection delegate
                // ignores, so the idle timer for an empty line (after Return, say) starts here
                scheduleInsertAffordanceTimer(in: textView)
            }
            let storage = textView.textStorage
            if highlightIncrementally(in: textView, storage: storage) {
                pendingRawSelection = nil
                return
            }
            forceFullRestyle = false
            fullPassCount += 1
            isHighlighting = true
            let savedOffset = textView.contentOffset
            let savedRawSelection = pendingRawSelection ?? rawRange(forStorage: textView.selectedRange, in: textView)
            pendingRawSelection = nil

            let rawText = swashRawMarkdown(from: storage)
            textView.removeAllTableViews()
            // Styled apart and copied in, so unchanged text and attachments are attribute changes
            // only, which keep UIKit's undo history (GOTCHAS #131)
            let styled = NSTextStorage(string: rawText, attributes: baseAttributes)
            let document: MarkdownDocument
            if let cached = textView.cachedDocument(for: rawText, flavor: parent.flavor) {
                document = cached
            } else {
                if TypingProfiler.enabled { TypingProfiler.highlightParseCount += 1 }
                document = MarkdownDocument.parse(rawText, flavor: parent.flavor)
            }
            cachedParsedDocument = (rawText, parent.flavor, document)
            textView.seedCachedFormatting(text: rawText, flavor: parent.flavor, document: document)
            let styler = MarkdownEditorStyler(storage: styled, document: document)
            styler.typography = parent.typography
            styler.editingSelection = textView.isEditable ? savedRawSelection : nil
            configureRichPreviews(styler, for: textView)
            styler.style()
            revealedRichBlock = styler.revealedRichBlock
            collectRichPreviews(from: styler, fullPass: true)
            collapseAttachments(styler.attachments, shift: 0, into: styled, in: textView)
            storage.beginEditing()
            Self.copy(styled, into: storage, replacing: NSRange(location: 0, length: storage.length))
            storage.endEditing()
            cachedOffsetMap = nil
            isHighlighting = false

            lastBlocks = Self.blockSummaries(document, raw: rawText as NSString)
            lastRawLength = (rawText as NSString).length
            finishStyling(in: textView, rawText: rawText, savedRawSelection: savedRawSelection, savedOffset: savedOffset)
        }

        /// Restyles only the top-level blocks that changed since the last pass. Returns false when a
        /// full pass is required (first pass, definitions changed, or the change cannot be localised).
        private func highlightIncrementally(in textView: StyledUITextView, storage: NSTextStorage) -> Bool {
            let incStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            defer {
                if TypingProfiler.enabled {
                    TypingProfiler.highlightIncrementallyMs += (CFAbsoluteTimeGetCurrent() - incStart) * 1000.0
                }
            }
            guard !forceFullRestyle, let previous = lastBlocks else { return false }
            let savedOffset = textView.contentOffset
            let savedRawSelection = pendingRawSelection ?? rawRange(forStorage: textView.selectedRange, in: textView)

            let rawText = swashRawMarkdown(from: storage)
            let raw = rawText as NSString
            let parseStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            let document: MarkdownDocument
            if let cached = textView.cachedDocument(for: rawText, flavor: parent.flavor) {
                document = cached
            } else {
                if TypingProfiler.enabled { TypingProfiler.highlightParseCount += 1 }
                document = MarkdownDocument.parse(rawText, flavor: parent.flavor)
            }
            if TypingProfiler.enabled { TypingProfiler.highlightParseMs += (CFAbsoluteTimeGetCurrent() - parseStart) * 1000.0 }
            cachedParsedDocument = (rawText, parent.flavor, document)
            textView.seedCachedFormatting(text: rawText, flavor: parent.flavor, document: document)
            let blocks = document.root.children
            let current = Self.blockSummaries(document, raw: raw)

            var prefix = 0
            while prefix < min(previous.count, current.count),
                  previous[prefix].source == current[prefix].source, previous[prefix].range == current[prefix].range { prefix += 1 }
            var suffix = 0
            while suffix < min(previous.count, current.count) - prefix {
                let old = previous[previous.count - 1 - suffix]
                let new = current[current.count - 1 - suffix]
                guard old.source == new.source, lastRawLength - old.range.location == raw.length - new.range.location else { break }
                suffix += 1
            }
            let changedOld = previous[prefix..<(previous.count - suffix)]
            let changedNew = current[prefix..<(current.count - suffix)]
            if changedOld.contains(where: { $0.isDefinition }) || changedNew.contains(where: { $0.isDefinition }) { return false }

            // The last unchanged leading block is restyled too (its trailing line break may have been
            // retyped); the region starts at the beginning of that block's line.
            let firstStyled = max(0, prefix - 1)
            let start = prefix > 0 ? raw.lineRange(for: NSRange(location: current[firstStyled].range.location, length: 0)).location : 0
            let end = suffix > 0 ? current[current.count - suffix].range.location : raw.length
            guard end >= start else { return false }

            let map = offsetMap(for: textView)
            let storageStart = map.storageLocation(forRaw: start, roundUp: false)
            let storageEnd = map.storageLocation(forRaw: end, roundUp: true)
            guard storageEnd >= storageStart, storageEnd <= storage.length else { return false }
            let storageRegion = NSRange(location: storageStart, length: storageEnd - storageStart)

            incrementalPassCount += 1
            isHighlighting = true
            storage.beginEditing()
            var reusableTables: [String: [TableTextAttachment]] = [:]
            var reusableImages: [String: [ImageTextAttachment]] = [:]
            storage.enumerateAttribute(.attachment, in: storageRegion, options: []) { value, _, _ in
                if let table = value as? TableTextAttachment {
                    reusableTables[table.rawMarkdown, default: []].append(table)
                } else if let image = value as? ImageTextAttachment {
                    reusableImages[image.rawMarkdown, default: []].append(image)
                }
            }
            // The region is styled apart, from its raw text, and copied in: where its characters
            // come out the same (an unchanged table or image collapses to the same attachment
            // character) only attributes change. A character edit made outside UIKit's own input
            // clears the text view's undo and redo history (GOTCHAS #131)
            let rawRegion = raw.substring(with: NSRange(location: start, length: end - start))
            let styled = NSTextStorage(string: rawRegion, attributes: baseAttributes)

            let styler = MarkdownEditorStyler(storage: styled, document: document, storageShift: start)
            styler.typography = parent.typography
            styler.editingSelection = textView.isEditable ? savedRawSelection : nil
            configureRichPreviews(styler, for: textView)
            let stylerStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            styler.style(blocks: Array(blocks[firstStyled..<(blocks.count - suffix)]))
            if TypingProfiler.enabled { TypingProfiler.highlightStylerMs += (CFAbsoluteTimeGetCurrent() - stylerStart) * 1000.0 }
            if let revealed = styler.revealedRichBlock {
                revealedRichBlock = revealed
            } else if let old = revealedRichBlock, old.range.location >= start, old.range.location < end {
                revealedRichBlock = nil
            }
            collectRichPreviews(from: styler, fullPass: false)
            let collapseStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            collapseAttachments(styler.attachments, shift: start, into: styled, in: textView,
                                reusableTables: &reusableTables, reusableImages: &reusableImages)
            if TypingProfiler.enabled { TypingProfiler.collapseAttachmentsMs += (CFAbsoluteTimeGetCurrent() - collapseStart) * 1000.0 }
            for remaining in reusableTables.values {
                for table in remaining {
                    table.host?.view.removeFromSuperview()
                }
            }
            let copyStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            Self.copy(styled, into: storage, replacing: storageRegion)
            if TypingProfiler.enabled { TypingProfiler.copyToStorageMs += (CFAbsoluteTimeGetCurrent() - copyStart) * 1000.0 }
            storage.endEditing()
            isHighlighting = false

            lastBlocks = current
            lastRawLength = raw.length
            let finishStart = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
            finishStyling(in: textView, rawText: rawText, savedRawSelection: savedRawSelection, savedOffset: savedOffset)
            if TypingProfiler.enabled { TypingProfiler.finishStylingMs += (CFAbsoluteTimeGetCurrent() - finishStart) * 1000.0 }
            return true
        }

        /// Puts `styled` in place of `region` of `storage`: its attributes alone when the characters
        /// are the same, so the text view's undo history stays (GOTCHAS #131).
        static func copy(_ styled: NSAttributedString, into storage: NSTextStorage, replacing region: NSRange) {
            guard (storage.string as NSString).substring(with: region) == styled.string else {
                storage.replaceCharacters(in: region, with: styled)
                return
            }
            styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length), options: []) { attributes, range, _ in
                storage.setAttributes(attributes, range: NSRange(location: region.location + range.location, length: range.length))
            }
        }

        /// Replaces table and image source (raw ranges, less `shift`) in `storage` with attachments, last first.
        private func collapseAttachments(_ requests: [EditorAttachmentRequest], shift: Int, into storage: NSTextStorage,
                                         in textView: StyledUITextView) {
            var emptyTables: [String: [TableTextAttachment]] = [:]
            var emptyImages: [String: [ImageTextAttachment]] = [:]
            collapseAttachments(requests, shift: shift, into: storage, in: textView,
                                reusableTables: &emptyTables, reusableImages: &emptyImages)
        }

        private func collapseAttachments(_ requests: [EditorAttachmentRequest], shift: Int, into storage: NSTextStorage,
                                         in textView: StyledUITextView,
                                         reusableTables: inout [String: [TableTextAttachment]],
                                         reusableImages: inout [String: [ImageTextAttachment]]) {
            for request in requests.sorted(by: { $0.range.location > $1.range.location }) {
                let range = NSIntersectionRange(NSRange(location: request.range.location - shift, length: request.range.length),
                                                NSRange(location: 0, length: storage.length))
                guard range.length > 0 else { continue }
                let attachment: NSTextAttachment
                switch request.kind {
                case .table(let source, let headers, let alignments, let rows):
                    if var queue = reusableTables[source], !queue.isEmpty, queue[0].flavor == parent.flavor {
                        let existing = queue.removeFirst()
                        reusableTables[source] = queue
                        attachment = existing
                    } else {
                        let data = MarkdownTableData(headers: headers, alignments: alignments, rows: rows)
                        let table = TableTextAttachment(tableData: data, flavor: parent.flavor, originalMarkdown: source, onUpdate: nil)
                        table.onUpdate = { [weak self, weak table, weak textView] updated in
                            guard let self = self, let table = table, let textView = textView else { return }
                            table.tableData = updated
                            // The table's raw length may have changed; restyle fully next time
                            self.cachedOffsetMap = nil
                            self.forceFullRestyle = true
                            self.parent.text = swashRawMarkdown(from: textView.textStorage)
                        }
                        attachment = table
                    }
                case .image(let alt, let urlString, let rawMarkdown, let width):
                    if var queue = reusableImages[rawMarkdown], !queue.isEmpty,
                       queue[0].alt == alt, queue[0].urlString == urlString {
                        let existing = queue.removeFirst()
                        reusableImages[rawMarkdown] = queue
                        attachment = existing
                    } else {
                        let cleaned = MarkdownParser.cleanImageURLAndTitle(urlString)
                        let image: UIImage
                        if let resolved = MarkdownParser.resolveImage(urlString: cleaned.url, baseURL: parent.baseURL) {
                            let available = max(120, textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right - 24)
                            image = MarkdownParser.scaleImageForEditor(resolved, maxWidth: min(available, width ?? available))
                        } else {
                            image = MarkdownParser.placeholderImage(alt: alt)
                        }
                        if TypingProfiler.enabled { TypingProfiler.imageAttachmentCreateCount += 1 }
                        attachment = ImageTextAttachment(image: image, alt: alt, urlString: urlString, rawMarkdown: rawMarkdown)
                    }
                case .mermaid(let source, let rawMarkdown):
                    attachment = renderedAttachment(.mermaid, source: source, fontSize: 13, rawMarkdown: rawMarkdown, location: request.range.location, in: textView)
                case .math(let source, let rawMarkdown, let fontSize):
                    attachment = renderedAttachment(.displayMath, source: source, fontSize: fontSize, rawMarkdown: rawMarkdown, location: request.range.location, in: textView)
                case .genui(let block, let rawMarkdown):
                    let image = MarkdownParser.placeholderImage(alt: "GenUI: \(block.kind.rawValue)")
                    attachment = ImageTextAttachment(image: image, alt: "GenUI: \(block.kind.rawValue)", urlString: "", rawMarkdown: rawMarkdown)
                }
                let replacement = NSMutableAttributedString(attachment: attachment)
                replacement.addAttributes(baseAttributes, range: NSRange(location: 0, length: replacement.length))
                storage.replaceCharacters(in: range, with: replacement)
            }
        }

        /// A Mermaid or display-maths block's rendering, by RichContentRenderer. The last good render (or a
        /// placeholder) stands in until it lands; a failed formula shows its error.
        private func renderedAttachment(_ kind: RichContentRenderer.Kind, source: String, fontSize: CGFloat, rawMarkdown: String,
                                        location: Int, in textView: StyledUITextView) -> NSTextAttachment {
            let alt = kind.attachmentAlt
            let render = RichContentRenderer.Request(kind: kind, source: source, dark: textView.traitCollection.userInterfaceStyle == .dark, fontSize: fontSize)
            var image: UIImage
            switch RichContentRenderer.cachedOrRequest(render, owner: RichContentRenderer.RichPreviewSlot(owner: ObjectIdentifier(self), location: location)) {
            case .rendered(let rendered):
                image = rendered.image
                richPreviewMemory[location] = rendered
            case .failed(let message):
                image = kind == .mermaid
                    ? richPreviewMemory[location]?.image ?? MarkdownParser.placeholderImage(alt: alt)
                    : MarkdownParser.placeholderImage(alt: kind.failureSummary(message), symbol: "exclamationmark.triangle")
            case nil:
                image = richPreviewMemory[location]?.image ?? MarkdownParser.placeholderImage(alt: alt)
                if RichContentRenderer.isAvailable { pendingRichPreviews.append((location, render)) }
            }
            let available = max(120, textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right - 24)
            image = MarkdownParser.scaleImageForEditor(image, maxWidth: min(550, available))
            return ImageTextAttachment(image: image, alt: alt, urlString: "", rawMarkdown: rawMarkdown)
        }

        /// Bookkeeping after a styling pass: selection, scroll position, state.
        private func finishStyling(in textView: StyledUITextView, rawText: String, savedRawSelection: NSRange, savedOffset: CGPoint) {
            cachedOffsetMap = nil
            highlightedGeneration = editGeneration
            let restored = storageRange(forRaw: savedRawSelection, in: textView)
            isHighlighting = true
            if textView.selectedRange != restored {
                textView.selectedRange = restored
            }
            lastSelection = restored
            isHighlighting = false
            textView.typingAttributes = typingAttributesAfterStyling(in: textView)
            applyFocus(in: textView)
            if parent.writingOptions.typewriter, !isCaretCentringHeld {
                centerCaret(in: textView)
            } else if textView.contentOffset != savedOffset, !textView.isFirstResponder || textView.isDragging || textView.isDecelerating {
                textView.contentOffset = savedOffset
            }
            textView.setNeedsOverlayLayout()
            textView.refreshFormattingBarState()
            // Undo and Redo in the toolbar read the history again: a restyle that had to rewrite
            // characters (a new table or image) cleared it (GOTCHAS #131)
            NotificationCenter.default.post(name: StyledUITextView.didRestyle, object: textView)
            lastStyledText = rawText
            lastFlavor = parent.flavor
            lastBaseURL = parent.baseURL
        }

        // MARK: Rendered math and Mermaid

        private var richPreviewMemory: [Int: RichContentRenderer.Rendered] = [:]
        private var pendingRichPreviews: [(location: Int, request: RichContentRenderer.Request)] = []
        private var richPreviewsDark = false
        private var richPreviewRefreshScheduled = false
        private var observesRichRenders = false

        private func configureRichPreviews(_ styler: MarkdownEditorStyler, for textView: UITextView) {
            guard RichContentRenderer.isAvailable else { return }
            if !observesRichRenders {
                observesRichRenders = true
                NotificationCenter.default.addObserver(self, selector: #selector(handleRichContentRendered(_:)), name: RichContentRenderer.didRender, object: nil)
            }
            styler.richPreviewDark = textView.traitCollection.userInterfaceStyle == .dark
            let width = textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right
                - textView.textContainer.lineFragmentPadding * 2
            // Leave room for the code block's padding and border
            styler.richPreviewMaxWidth = max(120, min(900, width - 48))
            styler.richPreviewMemory = richPreviewMemory
        }

        private func collectRichPreviews(from styler: MarkdownEditorStyler, fullPass: Bool) {
            guard RichContentRenderer.isAvailable else { return }
            richPreviewMemory = styler.richPreviewMemory
            richPreviewsDark = styler.richPreviewDark
            if fullPass {
                pendingRichPreviews = styler.pendingRichPreviews
            } else {
                pendingRichPreviews += styler.pendingRichPreviews
            }
        }

        @objc private func handleRichContentRendered(_ notification: Notification) {
            guard !pendingRichPreviews.isEmpty, !richPreviewRefreshScheduled else { return }
            richPreviewRefreshScheduled = true
            DispatchQueue.main.async { [weak self] in self?.refreshRichPreviews() }
        }

        /// Restyles just the blocks whose renders have landed.
        private func refreshRichPreviews() {
            richPreviewRefreshScheduled = false
            guard let textView = textView, lastStyledText != nil, !isHighlighting else { return }
            let ready = pendingRichPreviews.filter { RichContentRenderer.cachedOutcome($0.request) != nil }
            guard !ready.isEmpty else { return }
            pendingRichPreviews.removeAll { pending in ready.contains { $0.request == pending.request } }
            // A diagram that only had its badge so far fades in (RichPreviewFade)
            let firstDiagrams = ready.filter { $0.request.kind == .mermaid && richPreviewMemory[$0.location] == nil }.map(\.location)
            if var blocks = lastBlocks {
                for item in ready {
                    if let index = blocks.firstIndex(where: { NSLocationInRange(item.location, $0.range) }) {
                        blocks[index].source = "\u{0}" + blocks[index].source
                    }
                }
                lastBlocks = blocks
            } else {
                forceFullRestyle = true
            }
            highlight(in: textView)
            for location in firstDiagrams where richPreviewMemory[location] != nil {
                RichPreviewFade.fadeIn(attachmentAt: storageRange(forRaw: NSRange(location: location, length: 0), in: textView).location, in: textView)
            }
        }

        /// Rendered previews are drawn for one appearance; switching re-renders them.
        func appearanceChanged(in textView: StyledUITextView) {
            guard lastStyledText != nil, RichContentRenderer.isAvailable, !richPreviewMemory.isEmpty || !pendingRichPreviews.isEmpty else { return }
            guard (textView.traitCollection.userInterfaceStyle == .dark) != richPreviewsDark else { return }
            forceFullRestyle = true
            highlight(in: textView)
        }

        /// The editor width changed: rendered previews and images are sized to it.
        func widthChanged(in textView: StyledUITextView) {
            guard lastStyledText != nil else { return }
            forceFullRestyle = true
            highlight(in: textView)
        }

        /// Typography changed in Settings (or Dynamic Type): new page colour, column and a full restyle.
        func applyTypography(in textView: StyledUITextView) {
            textView.backgroundColor = parent.typography.theme.background ?? .systemBackground
            updateColumnInsets(in: textView)
            textView.typingAttributes = baseAttributes
            scheduleFullRestyle()
        }

        /// The readable column centres the text in `readableColumnWidth` (scaled like the text);
        /// typewriter scrolling adds half a screen above and below so the first and last lines can
        /// be centred; full width keeps the standard margins.
        func updateColumnInsets(in textView: StyledUITextView) {
            let typography = parent.typography
            let options = parent.writingOptions
            var side: CGFloat = 14
            if typography.lineWidth == .readable || options.readableColumn {
                let column = (options.readableColumn ? options.columnWidth : typography.readableColumnWidth) * MarkdownEditorStyler.fontScale
                side = max(14, ((textView.bounds.width - column) / 2).rounded())
            }
            let vertical: CGFloat = options.typewriter ? max(20, (textView.bounds.height / 2).rounded()) : 20
            let insets = UIEdgeInsets(top: vertical, left: side, bottom: vertical, right: side)
            let wasLaidOut = (insetsAppliedAtHeight ?? 0) > 0
            insetsAppliedAtHeight = textView.bounds.height
            let previous = textView.textContainerInset
            guard previous != insets else { return }
            textView.textContainerInset = insets
            // A change in the top inset moves the text by that much: typewriter turning on as the
            // document enters writing, and its half-screen inset following the view's height as the
            // keyboard shrinks the editor. Move the offset with it in the same pass so the text stays
            // where it was (plan section 3, item 2; GOTCHAS #141). Assigned, not
            // `setContentOffset(_:animated:)` (GOTCHAS #132). Not before the first real layout,
            // which has no reading position to keep.
            let shift = insets.top - previous.top
            if wasLaidOut, shift != 0, textView.bounds.height > 0 {
                textView.contentOffset.y = max(-textView.adjustedContentInset.top, textView.contentOffset.y + shift)
            }
            centerCaret(in: textView)
            revealHeldCaret(in: textView)
        }

        /// While centring is held after entering writing, a caret the keyboard now covers is
        /// scrolled just into view, as UIKit does without typewriter, rather than centred.
        func revealHeldCaret(in textView: StyledUITextView) {
            guard isCaretCentringHeld, textView.isEditable,
                  textView.bounds.height > 0, textView.textStorage.length > 0 else { return }
            let layoutManager = textView.layoutManager
            let location = min(textView.selectedRange.location, textView.textStorage.length - 1)
            let glyph = layoutManager.glyphIndexForCharacter(at: location)
            var line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            line.origin.y += textView.textContainerInset.top
            let insets = textView.adjustedContentInset
            let visibleTop = textView.contentOffset.y + insets.top
            let visibleBottom = textView.contentOffset.y + textView.bounds.height - insets.bottom
            guard visibleBottom - visibleTop >= line.height else { return }
            var y = textView.contentOffset.y
            if line.maxY > visibleBottom {
                y += line.maxY - visibleBottom
            } else if line.minY < visibleTop {
                y -= visibleTop - line.minY
            } else {
                return
            }
            textView.contentOffset.y = y.rounded()
        }

        // MARK: Writing modes

        /// How long Focus dimming takes to fade in (plan section 3, item 3).
        static let focusFadeDuration: TimeInterval = 0.2

        func applyWritingOptions(_ options: WritingOptions, in textView: StyledUITextView) {
            guard options != lastWritingOptions else { return }
            let fadesFocusIn = lastWritingOptions.focus == nil && options.focus != nil && textView.window != nil
            lastWritingOptions = options
            updateColumnInsets(in: textView)
            if fadesFocusIn {
                // Focus dimming changes only colour: cross-dissolve to it rather than snapping
                UIView.transition(with: textView, duration: Self.focusFadeDuration,
                                  options: [.transitionCrossDissolve, .allowUserInteraction, .allowAnimatedContent]) {
                    self.applyFocus(in: textView)
                    textView.layoutIfNeeded()
                }
            } else {
                applyFocus(in: textView)
            }
            centerCaret(in: textView)
        }

        /// Holds typewriter centring as the document enters writing: the text stays where it was
        /// read, and centring starts with the first edit or caret move after the trigger that
        /// entered writing has placed its caret (armed on the next turn of the main queue).
        func holdCaretCentringForEntry() {
            isCaretCentringHeld = true
            isCaretCentringHoldArmed = false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isCaretCentringHeld else { return }
                self.isCaretCentringHoldArmed = true
            }
        }

        /// The caret moved, or the text changed, after entering writing: centring starts again,
        /// and its first scroll is animated.
        private func releaseCaretCentringHold() {
            guard isCaretCentringHeld, isCaretCentringHoldArmed else { return }
            isCaretCentringHeld = false
            isCaretCentringHoldArmed = false
            animatesNextCentring = true
        }

        /// Dims everything outside the focused paragraph or sentence in `StyledLayoutManager`,
        /// leaving the text storage's attributes unchanged.
        func applyFocus(in textView: StyledUITextView) {
            guard let layoutManager = textView.layoutManager as? StyledLayoutManager else { return }
            let storage = textView.textStorage
            let newFocused: NSRange?
            if let unit = parent.writingOptions.focus, storage.length > 0 {
                newFocused = FocusUnit.range(unit, around: textView.selectedRange, in: storage.string as NSString)
            } else {
                newFocused = nil
            }
            guard layoutManager.focusedCharacterRange != newFocused else { return }
            let oldFocused = layoutManager.focusedCharacterRange
            layoutManager.focusedCharacterRange = newFocused
            let whole = NSRange(location: 0, length: storage.length)
            if oldFocused == nil || newFocused == nil {
                layoutManager.invalidateDisplay(forCharacterRange: whole)
            } else {
                if let old = oldFocused { layoutManager.invalidateDisplay(forCharacterRange: NSIntersectionRange(old, whole)) }
                if let new = newFocused { layoutManager.invalidateDisplay(forCharacterRange: NSIntersectionRange(new, whole)) }
            }
            textView.setNeedsDisplay()
        }

        /// Scrolls so the caret's line sits in the middle of the visible area (not while the user is dragging).
        func centerCaret(in textView: StyledUITextView) {
            guard parent.writingOptions.typewriter, !isCaretCentringHeld, !textView.isDragging, !textView.isTracking,
                  textView.bounds.height > 0 else { return }
            let layoutManager = textView.layoutManager
            let storage = textView.textStorage
            layoutManager.ensureLayout(for: textView.textContainer)
            let location = textView.selectedRange.location
            var line: CGRect
            if location >= storage.length, !layoutManager.extraLineFragmentRect.isEmpty {
                line = layoutManager.extraLineFragmentRect
            } else if layoutManager.numberOfGlyphs > 0 {
                let glyph = layoutManager.glyphIndexForCharacter(at: min(location, storage.length - 1))
                line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            } else {
                return
            }
            line.origin.y += textView.textContainerInset.top
            let insets = textView.adjustedContentInset
            let visibleHeight = max(1, textView.bounds.height - insets.top - insets.bottom)
            let minY = -insets.top
            let maxY = max(minY, textView.contentSize.height - textView.bounds.height + insets.bottom)
            let targetY = (line.midY - insets.top - visibleHeight / 2).rounded()
            let y = min(max(minY, targetY), maxY)
            let animated = animatesNextCentring
            animatesNextCentring = false
            guard abs(textView.contentOffset.y - y) > 0.5 else { return }
            let target = CGPoint(x: textView.contentOffset.x, y: y)
            if animated, textView.window != nil {
                // The offset is set at once (only its drawing animates), so UITextView records it:
                // an in-flight `setContentOffset(_:animated: true)` is undone when the text
                // container next changes size (`_updateContentSize` restores the recorded position)
                UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    textView.contentOffset = target
                }
            } else {
                textView.setContentOffset(target, animated: false)
            }
        }
    }
}

/// The Edit Text text view: maps selections and edits to raw Markdown, toggles task checkboxes on
/// tap, and hosts table attachments' SwiftUI views over the space they reserve.
final class StyledUITextView: MarkdownEditingTextView {
    /// Posted after each styling pass, with the text view as its object.
    static let didRestyle = Notification.Name("SwashStyledTextViewDidRestyle")

    weak var coordinator: StyledTextView.Coordinator?
    private var lastLayoutWidth: CGFloat = 0
    private var lastLayoutHeight: CGFloat = 0
    private var placedTables: [ObjectIdentifier: TableTextAttachment] = [:]
    /// The '+' insert affordance overlay button shown on empty line pause.
    private(set) var insertAffordanceButton: InsertAffordanceButton?
    /// The checkbox (and diagram and image) tap's delegate. Not the text view itself: a scroll view is already the
    /// delegate of its own pan and text gestures, and overriding those callbacks would filter them too.
    private let taskTapFilter = TaskTapFilter()
    /// The checkbox, diagram and image tap.
    private(set) var taskTapRecognizer: UITapGestureRecognizer!
    /// While writing, a double tap on a diagram or formula opens it full screen (a single tap opens its source).
    private(set) var richBlockDoubleTapRecognizer: UITapGestureRecognizer!

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        (layoutManager as? StyledLayoutManager)?.styledTextView = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTaskTap(_:)))
        taskTapFilter.textView = self
        tap.delegate = taskTapFilter
        addGestureRecognizer(tap)
        taskTapRecognizer = tap
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleRichBlockDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = taskTapFilter
        addGestureRecognizer(doubleTap)
        richBlockDoubleTapRecognizer = doubleTap
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.coordinator?.appearanceChanged(in: self)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var markdownSelection: NSRange {
        coordinator?.rawRange(forStorage: selectedRange, in: self) ?? selectedRange
    }

    override func setMarkdownSelection(_ rawSelection: NSRange) {
        guard let coordinator else { return super.setMarkdownSelection(rawSelection) }
        coordinator.setMarkdownSelection(rawSelection, in: self)
    }

    override var markdownText: String {
        swashRawMarkdown(from: textStorage)
    }

    /// Find's replacements restyle the blocks they touched (GOTCHAS #20).
    override func didReplaceFoundText() {
        guard let coordinator else { return super.didReplaceFoundText() }
        coordinator.didReplaceFoundText(in: self)
    }

    override func applyMarkdownEdit(_ edit: MarkdownEdit, actionName: String) {
        guard let coordinator = coordinator else { return super.applyMarkdownEdit(edit, actionName: actionName) }
        coordinator.applyEdit(in: self, newRawText: edit.text, rawSelection: edit.selection, actionName: actionName)
    }

    /// Set during `super.layoutSubviews()`, which would restore the reading position too early.
    private var isInSuperLayout = false

    override func layoutSubviews() {
        isInSuperLayout = true
        super.layoutSubviews()
        isInSuperLayout = false
        defer { keepReadingPositionAcrossWidthChange() }
        let widthChanged = abs(bounds.width - lastLayoutWidth) > 1
        let heightChanged = abs(bounds.height - lastLayoutHeight) > 1
        if widthChanged || heightChanged {
            let isFirstLayout = lastLayoutWidth == 0
            lastLayoutWidth = bounds.width
            lastLayoutHeight = bounds.height
            coordinator?.updateColumnInsets(in: self)
            if widthChanged {
                needsOverlayLayout = true
                if !isFirstLayout {
                    coordinator?.widthChanged(in: self)
                    // The text settles at its new width a pass later (a fold, a rotation): measure
                    // the partner's marks and open choices again then, or they stay where the
                    // old layout had them
                    DispatchQueue.main.async { [weak self] in self?.coordinator?.refreshPartnerLayout() }
                }
            }
        }
        // Tables and badge buttons are content subviews: they scroll with the text, so they only
        // move after a restyle or a size change, not on every scroll frame
        if needsOverlayLayout {
            needsOverlayLayout = false
            layoutTableViews()
            layoutCodeBadgeButtons()
            layoutInsertAffordance()
            coordinator?.refreshPartnerDrawing()
        }
    }

    /// Runs after the column insets above, not from `super.layoutSubviews()`, where the old
    /// insets would put the text in the wrong place.
    override func keepReadingPositionAcrossWidthChange() {
        guard !isInSuperLayout else { return }
        super.keepReadingPositionAcrossWidthChange()
    }

    /// Set when the text or its layout changed, so the next layout pass repositions the overlays.
    private var needsOverlayLayout = true

    /// The overlays are placed in text-container coordinates plus this inset, so a new inset moves
    /// them too: typewriter scrolling's half-screen top inset following the keyboard as the
    /// document enters writing would otherwise leave tables where the text used to be (GOTCHAS #162).
    override var textContainerInset: UIEdgeInsets {
        didSet {
            if textContainerInset != oldValue { setNeedsOverlayLayout() }
        }
    }

    func setNeedsOverlayLayout() {
        needsOverlayLayout = true
        setNeedsLayout()
    }


    // MARK: - Insert Affordance Overlay

    override func presentInsertPanel(targeting location: Int? = nil) {
        dismissBlockMenu()
        super.presentInsertPanel(targeting: location)
    }

    func handleInsertAffordanceTap() {
        hideInsertAffordance(animated: false)
        coordinator?.cancelInsertAffordanceTimer()
        let rawLocation = coordinator?.rawRange(forStorage: selectedRange, in: self).location ?? selectedRange.location
        presentInsertPanel(targeting: rawLocation)
    }

    func showInsertAffordance(at caretRect: CGRect) {
        let button: InsertAffordanceButton
        if let existing = insertAffordanceButton {
            button = existing
        } else {
            let newButton = InsertAffordanceButton { [weak self] in
                guard let self = self else { return }
                self.handleInsertAffordanceTap()
            }
            addSubview(newButton)
            insertAffordanceButton = newButton
            button = newButton
        }

        let wasShowing = button.isShowing
        let rightToLeft = selectedTextRange.map { insertAffordanceIsRightToLeft(at: $0.start) } ?? false
        button.place(in: Self.insertAffordanceFrame(at: caretRect, rightToLeft: rightToLeft))
        button.fadeIn()
        guard !wasShowing, UIAccessibility.isVoiceOverRunning else { return }
        // Queued after whatever VoiceOver is reading; the Insert Block action on the text view (or
        // the button itself, which is an element while shown) opens the panel
        UIAccessibility.post(notification: .announcement,
                             argument: NSAttributedString(string: "Insert block button available",
                                                          attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }

    /// The affordance's 24-point circle, just after the caret in the line's writing direction, so
    /// it never covers the caret (#382). The leading margin is too narrow for it on iPhone, so it
    /// sits on the (empty) line itself on every device, and the line's first keystroke hides it.
    static func insertAffordanceFrame(at caret: CGRect, rightToLeft: Bool = false) -> CGRect {
        let size: CGFloat = 24
        // Clear of the caret by more than the 44-point hit area's 10-point overhang
        let gap: CGFloat = 12
        let x = rightToLeft ? caret.minX - gap - size : caret.maxX + gap
        return CGRect(x: x, y: caret.midY - size / 2, width: size, height: size)
    }

    /// Whether the line at the caret runs right to left (an empty line takes the typing direction).
    func insertAffordanceIsRightToLeft(at position: UITextPosition) -> Bool {
        baseWritingDirection(for: position, in: .forward) == .rightToLeft
    }

    /// While the affordance shows, VoiceOver users reach it from the text view (an element that
    /// hides its subviews) as an Insert Block action, and as an element after the text view.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            var actions = super.accessibilityCustomActions ?? []
            if insertAffordanceButton?.isShowing == true {
                actions.append(UIAccessibilityCustomAction(name: "Insert Block") { [weak self] _ in
                    self?.handleInsertAffordanceTap()
                    return true
                })
            }
            return actions
        }
        set { super.accessibilityCustomActions = newValue }
    }

    func hideInsertAffordance(animated: Bool = false) {
        guard let button = insertAffordanceButton else { return }
        if animated {
            button.fadeOut()
        } else {
            button.hideImmediate()
        }
    }

    private func layoutInsertAffordance() {
        guard coordinator?.insertAffordanceIsAvailable == true else {
            hideInsertAffordance(animated: false)
            return
        }
        guard let button = insertAffordanceButton, button.isShowing else { return }
        guard isFirstResponder, selectedRange.length == 0, coordinator?.isCaretOnEmptyLine(in: self) == true else {
            hideInsertAffordance(animated: false)
            return
        }
        guard let selectedTextRange = selectedTextRange else { return }
        let caret = caretRect(for: selectedTextRange.start)
        guard !caret.isNull, !caret.isInfinite else { return }
        button.place(in: Self.insertAffordanceFrame(at: caret, rightToLeft: insertAffordanceIsRightToLeft(at: selectedTextRange.start)))
    }

    // MARK: - Caret geometry

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard !rect.isNull, !rect.isInfinite else { return rect }
        let storage = textStorage
        guard storage.length > 0 else {
            let font = coordinator?.baseFont ?? (typingAttributes[.font] as? UIFont) ?? UIFont.preferredFont(forTextStyle: .body)
            rect.size.height = font.lineHeight
            return rect
        }

        let charIndex = max(0, min(storage.length, offset(from: beginningOfDocument, to: position)))
        let font = visibleFont(around: charIndex, in: storage)
            ?? coordinator?.baseFont
            ?? (typingAttributes[.font] as? UIFont)
            ?? UIFont.preferredFont(forTextStyle: .body)

        // Only the lines around the caret: UIKit asks for the caret often, and laying out the
        // whole container each time made typing in a long document lag
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: max(0, charIndex - 1), length: min(2, storage.length - max(0, charIndex - 1))))
        let baselineY: CGFloat
        if charIndex >= storage.length, !layoutManager.extraLineFragmentRect.isEmpty {
            let extraRect = layoutManager.extraLineFragmentRect
            baselineY = extraRect.minY + textContainerInset.top + font.ascender
        } else if layoutManager.numberOfGlyphs > 0 {
            let glyph: Int
            if charIndex > 0, charIndex < storage.length {
                let currentGlyph = layoutManager.glyphIndexForCharacter(at: charIndex)
                let currentLine = layoutManager.lineFragmentRect(forGlyphAt: currentGlyph, effectiveRange: nil)
                let prevGlyph = layoutManager.glyphIndexForCharacter(at: charIndex - 1)
                let prevLine = layoutManager.lineFragmentRect(forGlyphAt: prevGlyph, effectiveRange: nil)
                if prevLine.minY != currentLine.minY {
                    let superY = rect.midY - textContainerInset.top
                    if abs(superY - prevLine.midY) < abs(superY - currentLine.midY) {
                        glyph = prevGlyph
                    } else {
                        glyph = currentGlyph
                    }
                } else {
                    glyph = currentGlyph
                }
            } else {
                glyph = layoutManager.glyphIndexForCharacter(at: min(charIndex, max(0, storage.length - 1)))
            }

            let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let glyphY = layoutManager.location(forGlyphAt: glyph).y
            // A hidden prefix at the start of a line (such as `- ` on an empty list item) has a
            // 0.01 pt font, so its glyph's baseline offset is near 0 instead of the visible text's
            // ascender; fall back to `font.ascender` unless the glyph itself uses a visible font.
            let glyphChar = layoutManager.characterIndexForGlyph(at: glyph)
            let glyphFont = glyphChar < storage.length ? storage.attribute(.font, at: glyphChar, effectiveRange: nil) as? UIFont : nil
            if glyphY > 0, let glyphFont, glyphFont.pointSize >= 1 {
                baselineY = lineRect.minY + textContainerInset.top + glyphY
            } else {
                baselineY = lineRect.minY + textContainerInset.top + font.ascender
            }
        } else {
            baselineY = rect.minY + font.ascender
        }

        rect.origin.y = baselineY - font.ascender
        rect.size.height = font.lineHeight
        return rect
    }

    private func visibleFont(around charIndex: Int, in storage: NSTextStorage) -> UIFont? {
        let length = storage.length
        guard length > 0 else { return nil }
        let ns = storage.string as NSString

        func fontIfVisible(at i: Int) -> UIFont? {
            if storage.attribute(.attachment, at: i, effectiveRange: nil) != nil { return nil }
            guard let font = storage.attribute(.font, at: i, effectiveRange: nil) as? UIFont, font.pointSize >= 1 else { return nil }
            if let color = storage.attribute(.foregroundColor, at: i, effectiveRange: nil) as? UIColor, color == .clear || color.cgColor.alpha == 0 { return nil }
            return font
        }

        // Look backwards within the line (stopping at newline)
        if charIndex > 0 {
            var i = min(charIndex - 1, length - 1)
            while i >= 0 {
                let ch = ns.character(at: i)
                if ch == 0x0A { break }
                if let font = fontIfVisible(at: i) { return font }
                i -= 1
            }
        }

        // Look forwards within the line (stopping at newline)
        if charIndex < length {
            var i = max(0, charIndex)
            while i < length {
                let ch = ns.character(at: i)
                if ch == 0x0A { break }
                if let font = fontIfVisible(at: i) { return font }
                i += 1
            }
        }

        return nil
    }

    // MARK: Clipboard

    override func copy(_ sender: Any?) {
        EditorClipboard.copy(selectedRange, from: textStorage, flavor: flavor, folder: baseURL)
    }

    override func cut(_ sender: Any?) {
        guard selectedRange.length > 0 else { return }
        EditorClipboard.copy(selectedRange, from: textStorage, flavor: flavor, folder: baseURL)
        coordinator?.replaceSelection(with: "", in: self, actionName: "Cut")
    }

    /// Rich text (HTML, RTF) is converted to Markdown and Swash's own copies paste their raw
    /// Markdown; plain text also goes through `replaceSelection` so restyling stays in one undo step.
    override func paste(_ sender: Any?) {
        guard enterWriting(.paste, focus: true) else { return }
        if let text = EditorClipboard.markdownForPaste(from: .general) ?? UIPasteboard.general.string,
           let coordinator = coordinator {
            coordinator.replaceSelection(with: text, in: self, actionName: "Paste")
            return
        }
        super.paste(sender)
    }

    override func pasteAndMatchStyle(_ sender: Any?) {
        guard enterWriting(.paste, focus: true) else { return }
        if let text = UIPasteboard.general.string, let coordinator = coordinator {
            coordinator.replaceSelection(with: text, in: self, actionName: "Paste")
            return
        }
        super.pasteAndMatchStyle(sender)
    }

    // MARK: Code language

    private var badgeButtons: [UIButton] = []
    private var badgeButtonStates: [(language: String?, location: Int)] = []
    var codeBadgeButtons: [UIButton] { badgeButtons }

    /// An invisible button over each code block's language badge; tapping it opens the language menu.
    private func layoutCodeBadgeButtons() {
        let start = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
        defer {
            if TypingProfiler.enabled {
                TypingProfiler.layoutCodeBadgeButtonsMs += (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            }
        }
        guard let layoutManager = layoutManager as? StyledLayoutManager else { return }
        let badges = layoutManager.codeBadgeRects()
        while badgeButtons.count < badges.count {
            let button = UIButton(type: .custom)
            button.showsMenuAsPrimaryAction = true
            button.isPointerInteractionEnabled = true
            addSubview(button)
            badgeButtons.append(button)
        }
        for (index, button) in badgeButtons.enumerated() {
            guard index < badges.count else {
                button.isHidden = true
                continue
            }
            let badge = badges[index]
            button.isHidden = false
            let targetFrame = badge.rect.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top).insetBy(dx: -8, dy: -6)
            if button.frame != targetFrame {
                button.frame = targetFrame
            }
            let state = (language: badge.info.language, location: badge.location)
            if index >= badgeButtonStates.count {
                button.accessibilityLabel = "Code language: \(badge.info.title.capitalized)"
                button.accessibilityHint = "Double-tap or click to choose code language"
                button.menu = languageMenu(current: badge.info.language, location: badge.location)
                badgeButtonStates.append(state)
            } else if badgeButtonStates[index].language != state.language || badgeButtonStates[index].location != state.location {
                button.accessibilityLabel = "Code language: \(badge.info.title.capitalized)"
                button.accessibilityHint = "Double-tap or click to choose code language"
                button.menu = languageMenu(current: badge.info.language, location: badge.location)
                badgeButtonStates[index] = state
            }
        }
    }

    private func languageMenu(current: String?, location: Int) -> UIMenu {
        let selected = (current ?? "").lowercased()
        func action(_ title: String, _ value: String?) -> UIAction {
            UIAction(title: title, state: (value ?? "") == selected ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                guard self.enterWriting(.command, focus: true) else { return }
                self.coordinator?.setCodeLanguage(value, atStorageLocation: location, in: self)
            }
        }
        var languages = MarkdownEditingCommands.commonLanguages.map { action($0.capitalized, $0) }
        if !selected.isEmpty, !MarkdownEditingCommands.commonLanguages.contains(selected) {
            languages.insert(action(current ?? selected, current), at: 0)
        }
        return UIMenu(title: "Language", children: [
            UIMenu(options: .displayInline, children: [action("Plain Text", nil)]),
            UIMenu(options: .displayInline, children: languages),
        ])
    }

    // MARK: "/" block menu

    private var blockMenuChoice: ((MarkdownEditingCommands.BlockInsert) -> Void)?
    private(set) weak var blockMenuPopover: UIViewController?

    // MARK: - Key commands

    override var keyCommands: [UIKeyCommand]? {
        // Only while the menu is actually showing: a popover dismissed by tapping outside it
        // leaves `blockMenuChoice` set until the next "/".
        guard blockMenuChoice != nil, blockMenuPopover != nil || inputAccessoryView is BlockMenuBar else {
            return super.keyCommands
        }
        let esc = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleBlockMenuEscape(_:)))
        esc.wantsPriorityOverSystemBehavior = true
        if blockMenuPopover is BlockMenuViewController {
            let down = UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleBlockMenuDown(_:)))
            down.wantsPriorityOverSystemBehavior = true
            let up = UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handleBlockMenuUp(_:)))
            up.wantsPriorityOverSystemBehavior = true
            let ret = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleBlockMenuReturn(_:)))
            ret.wantsPriorityOverSystemBehavior = true
            return (super.keyCommands ?? []) + [down, up, ret, esc]
        }
        return (super.keyCommands ?? []) + [esc]
    }

    @objc func handleBlockMenuDown(_ command: UIKeyCommand) {
        if let menu = blockMenuPopover as? BlockMenuViewController {
            menu.selectNext()
        }
    }

    @objc func handleBlockMenuUp(_ command: UIKeyCommand) {
        if let menu = blockMenuPopover as? BlockMenuViewController {
            menu.selectPrevious()
        }
    }

    @objc func handleBlockMenuReturn(_ command: UIKeyCommand) {
        if let menu = blockMenuPopover as? BlockMenuViewController {
            menu.chooseSelected()
        }
    }

    @objc func handleBlockMenuEscape(_ command: UIKeyCommand) {
        dismissBlockMenu()
    }

    /// Offers the block types: a popover at the caret where there is room (iPad), otherwise a bar
    /// above the keyboard (iPhone).
    func presentBlockMenu(_ choose: @escaping (MarkdownEditingCommands.BlockInsert) -> Void) {
        dismissBlockMenu()
        blockMenuChoice = choose
        if traitCollection.horizontalSizeClass == .regular, let presenter = topViewController(), let caret = selectedTextRange?.end {
            let menu = BlockMenuViewController { [weak self] kind in self?.chooseBlock(kind) }
            menu.modalPresentationStyle = .popover
            if let popover = menu.popoverPresentationController {
                popover.sourceView = self
                popover.sourceRect = caretRect(for: caret)
                popover.permittedArrowDirections = [.up, .down]
                popover.delegate = menu
            }
            presenter.present(menu, animated: true)
            blockMenuPopover = menu
        } else {
            inputAccessoryView = BlockMenuBar(choose: { [weak self] kind in self?.chooseBlock(kind) },
                                              close: { [weak self] in self?.dismissBlockMenu() })
            reloadInputViews()
        }
    }

    private func chooseBlock(_ kind: MarkdownEditingCommands.BlockInsert) {
        let choose = blockMenuChoice
        dismissBlockMenu()
        choose?(kind)
    }

    /// Closes the block menu (leaving the typed "/" in place) and restores the formatting bar.
    func dismissBlockMenu() {
        guard blockMenuChoice != nil else { return }
        blockMenuChoice = nil
        if let popover = blockMenuPopover {
            popover.dismiss(animated: true)
            blockMenuPopover = nil
        }
        if inputAccessoryView is BlockMenuBar {
            restoreFormattingBar()
        }
    }

    private func topViewController() -> UIViewController? {
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            coordinator?.cancelInsertAffordanceTimer()
            coordinator?.scheduleInsertAffordanceTimer(in: self)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            coordinator?.cancelInsertAffordanceTimer()
            hideInsertAffordance(animated: false)
        }
        return resigned
    }

    // MARK: Task checkboxes

    @objc private func handleTaskTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if let marker = taskMarkerRange(at: point) {
            toggleTask(markerRange: marker)
        } else if let location = richBlockLocation(at: point) {
            // A tap on a diagram or formula while writing opens its source, with the caret in it
            if !isFirstResponder { _ = becomeFirstResponder() }
            coordinator?.revealRichBlock(atStorage: location, in: self)
        } else if taskTapFilter.heldFor <= Self.longestReadingTap {
            // A long press selects, as it does elsewhere (UIKit's tap still ends after one: GOTCHAS #139)
            openViewer(at: point)
        }
    }

    @objc private func handleRichBlockDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard let location = richBlockLocation(at: recognizer.location(in: self)),
              let attachment = textStorage.attribute(.attachment, at: location, effectiveRange: nil) as? ImageTextAttachment else { return }
        presentViewer(for: attachment)
    }

    /// Storage location of the collapsed display-maths or Mermaid block under `point` (view
    /// coordinates) while the text can be edited, if any.
    func richBlockLocation(at point: CGPoint) -> Int? {
        guard isEditable, let (index, attachment) = imageAttachment(at: point),
              MarkdownEditorStyler.editingCaretOffset(inRichBlock: attachment.rawMarkdown, alt: attachment.alt) != nil else { return nil }
        return index
    }

    /// The image, diagram or formula attachment drawn under `point` (view coordinates), and its storage location.
    func imageAttachment(at point: CGPoint) -> (Int, ImageTextAttachment)? {
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(containerPoint) else { return nil }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard index < textStorage.length, let attachment = textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? ImageTextAttachment else { return nil }
        return (index, attachment)
    }

    // MARK: Full-screen viewer

    /// What a single tap at `point` opens full screen: while reading, any image, diagram or formula;
    /// while writing, an image (a diagram's tap opens its source instead).
    func viewerTapTarget(at point: CGPoint) -> ImageTextAttachment? {
        guard let (_, attachment) = imageAttachment(at: point) else { return nil }
        if isEditable, MarkdownEditorStyler.editingCaretOffset(inRichBlock: attachment.rawMarkdown, alt: attachment.alt) != nil { return nil }
        return viewerItem(for: attachment) == nil ? nil : attachment
    }

    /// The first image, diagram or formula in `range` (storage) that the viewer can show.
    func viewableAttachment(in range: NSRange) -> ImageTextAttachment? {
        let range = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
        guard range.length > 0 else { return nil }
        var found: ImageTextAttachment?
        textStorage.enumerateAttribute(.attachment, in: range, options: []) { value, _, stop in
            guard let attachment = value as? ImageTextAttachment, viewerItem(for: attachment) != nil else { return }
            found = attachment
            stop.pointee = true
        }
        return found
    }

    func viewerItem(for attachment: ImageTextAttachment) -> AttachmentViewerItem? {
        AttachmentViewerItem.item(for: attachment, baseURL: coordinator?.parent.baseURL, dark: traitCollection.userInterfaceStyle == .dark)
    }

    /// Opens the image, diagram or formula a tap at `point` lands on full screen. Returns false when there's none.
    @discardableResult
    func openViewer(at point: CGPoint) -> Bool {
        guard let attachment = viewerTapTarget(at: point) else { return false }
        return presentViewer(for: attachment)
    }

    @discardableResult
    func presentViewer(for attachment: ImageTextAttachment) -> Bool {
        guard let item = viewerItem(for: attachment), let presenter = topViewController(),
              !(presenter is AttachmentViewerController) else { return false }
        presenter.present(AttachmentViewerController(item: item), animated: true)
        return true
    }

    /// Ticking a box is an edit: it enters writing, without the keyboard (READING_AND_WRITING_PLAN.md
    /// open question 6).
    func toggleTask(markerRange: NSRange) {
        guard enterWriting(.checkbox, focus: false) else { return }
        coordinator?.toggleTask(markerRange: markerRange, in: self)
    }

    /// Checkboxes have their own tap, and images and diagrams open full screen.
    override func readingTapShouldBegin(at point: CGPoint) -> Bool {
        taskMarkerRange(at: point) == nil && viewerTapTarget(at: point) == nil && super.readingTapShouldBegin(at: point)
    }

    /// Storage range of the task checkbox marker under `point` (view coordinates), if any.
    func taskMarkerRange(at point: CGPoint) -> NSRange? {
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        var lineGlyphs = NSRange()
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineGlyphs)
        let verticalMargin = max(0, (44.0 - lineRect.height) / 2.0)
        guard containerPoint.y >= lineRect.minY - verticalMargin, containerPoint.y <= lineRect.maxY + verticalMargin else { return nil }
        let lineCharacters = layoutManager.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        var hit: NSRange?
        textStorage.enumerateAttribute(.listMarker, in: lineCharacters, options: []) { value, range, stop in
            guard let info = value as? ListMarkerInfo, info.isTask else { return }
            let markerGlyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard let geometry = (layoutManager as? StyledLayoutManager)?.listMarkerGeometry(forMarkerGlyphs: markerGlyphs, indent: info.indent) else { return }
            let box = ListMarkerRenderer.checkboxRect(geometry)
            let boxSize = box.width
            let effectiveContentX = geometry.contentX
            let boxCenter = CGPoint(x: box.midX, y: box.midY)

            let hitTargetSize = ListMarkerRenderer.checkboxMetrics(for: geometry.font).hitTarget
            let minX = min(boxCenter.x - hitTargetSize / 2.0, effectiveContentX - max(44.0, boxSize + 12.0))
            let maxX = min(boxCenter.x + hitTargetSize / 2.0, effectiveContentX + 4.0)
            let minY = boxCenter.y - hitTargetSize / 2.0
            let maxY = boxCenter.y + hitTargetSize / 2.0

            if containerPoint.x >= minX && containerPoint.x <= maxX &&
               containerPoint.y >= minY && containerPoint.y <= maxY {
                hit = range
                stop.pointee = true
            }
        }
        return hit
    }

    // MARK: Tables

    /// A table attachment's SwiftUI view: read-only while the document is being read, at the size
    /// it has while editable, so entering writing doesn't move the text below it.
    private func tableView(for table: TableTextAttachment) -> InteractiveTableView {
        InteractiveTableView(
            tableData: table.tableData, flavor: table.flavor, isEditable: isEditable, reservesEditingSpace: true,
            fontSize: coordinator?.parent.typography.tableFontSize ?? CellTextField.defaultFontSize,
            onChange: { [weak table] data in table?.onUpdate?(data) },
            // A cell tapped while reading enters writing as it takes focus
            onRequestEditing: { [weak self] in self?.enterWriting(.tableCell, focus: false) ?? false })
    }

    /// Reading has no insert affordance and read-only tables. A new root view keeps the hosted
    /// table's state.
    override func editabilityDidChange() {
        super.editabilityDidChange()
        // Entering writing: typewriter centring waits for the first edit or caret move
        if isEditable { coordinator?.holdCaretCentringForEntry() }
        if !isEditable {
            coordinator?.cancelInsertAffordanceTimer()
            hideInsertAffordance(animated: false)
        }
        for table in placedTables.values {
            table.host?.rootView = tableView(for: table)
        }
    }

    /// While reading, the read-only text view's own taps (selection, text items) win over the
    /// hosted tables' SwiftUI taps, so a cell tapped to enter writing never heard it: they don't
    /// start over a table. Scrolling and long presses still do.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if !isEditable, gestureRecognizer is UITapGestureRecognizer, gestureRecognizer !== readingTapRecognizer {
            let point = gestureRecognizer.location(in: self)
            if placedTables.values.contains(where: { $0.host?.view.frame.contains(point) == true }) { return false }
        }
        // An image tapped to open full screen, or a diagram tapped to open its source, doesn't also move
        // the caret or select. UIKit's tap would otherwise win while the diagram's tap waits for a double tap.
        // UIKit's text taps (single, double and triple, and tap-and-a-half) aren't UITapGestureRecognizers.
        let isTextTap = gestureRecognizer.name.map { $0.hasPrefix("UITextInteractionName") && $0.contains("Tap") } ?? false
        if gestureRecognizer is UITapGestureRecognizer || isTextTap, gestureRecognizer.delegate !== taskTapFilter,
           gestureRecognizer !== readingTapRecognizer, gestureRecognizer !== partnerTapRecognizer {
            let point = gestureRecognizer.location(in: self)
            if viewerTapTarget(at: point) != nil || richBlockLocation(at: point) != nil { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// Removes every hosted table (before the storage is rebuilt).
    func removeAllTableViews() {
        for table in placedTables.values { table.host?.view.removeFromSuperview() }
        placedTables.removeAll()
    }

    /// Places each table attachment's SwiftUI view over the space its glyph reserves, measuring
    /// it so the reservation matches the table's real height.
    private func layoutTableViews() {
        let start = TypingProfiler.enabled ? CFAbsoluteTimeGetCurrent() : 0
        defer {
            if TypingProfiler.enabled {
                TypingProfiler.layoutTableViewsMs += (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            }
        }
        var current: [ObjectIdentifier: TableTextAttachment] = [:]
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length), options: []) { value, range, _ in
            guard let table = value as? TableTextAttachment else { return }
            current[ObjectIdentifier(table)] = table
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var frame = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            frame.origin.x += textContainerInset.left
            frame.origin.y += textContainerInset.top
            let host: UIHostingController<InteractiveTableView>
            if let existing = table.host {
                host = existing
            } else {
                if TypingProfiler.enabled { TypingProfiler.tableHostCreateCount += 1 }
                host = UIHostingController(rootView: tableView(for: table))
                host.view.backgroundColor = .clear
                host.sizingOptions = []
                table.host = host
            }
            if host.view.superview !== self { addSubview(host.view) }
            if table.measuredHeight == nil
                || abs((table.measuredWidth ?? -1) - frame.width) > 0.5
                || table.measuredData != table.tableData {
                let fitted = host.sizeThatFits(in: CGSize(width: frame.width, height: .greatestFiniteMagnitude)).height
                table.measuredWidth = frame.width
                table.measuredData = table.tableData
                if fitted > 0, abs(fitted - (table.measuredHeight ?? 0)) > 1 {
                    table.measuredHeight = fitted
                    layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
                    needsOverlayLayout = true
                    setNeedsLayout()
                }
            }
            frame.size.height = table.measuredHeight ?? frame.height
            if host.view.frame != frame { host.view.frame = frame }
        }
        for (id, table) in placedTables where current[id] == nil {
            table.host?.view.removeFromSuperview()
        }
        placedTables = current
    }
}
/// Lets the checkbox tap see only touches on a task checkbox, a diagram while writing, or what opens
/// full screen; and the diagram double tap only touches on a diagram while writing.
private final class TaskTapFilter: NSObject, UIGestureRecognizerDelegate {
    weak var textView: StyledUITextView?
    /// The touch the single tap saw, when it began, and whether it was on a diagram while writing.
    private weak var touch: UITouch?
    private var beganAt: TimeInterval = 0
    private var touchIsOnRichBlock = false

    /// How long the single tap's touch was held, touch-down to touch-up (read at the tap's action).
    var heldFor: TimeInterval { touch.map { $0.timestamp - beganAt } ?? 0 }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let textView = textView else { return false }
        let point = touch.location(in: textView)
        let onRichBlock = textView.richBlockLocation(at: point) != nil
        if gestureRecognizer === textView.richBlockDoubleTapRecognizer { return onRichBlock }
        self.touch = touch
        beganAt = touch.timestamp
        touchIsOnRichBlock = onRichBlock
        return textView.taskMarkerRange(at: point) != nil || onRichBlock || textView.viewerTapTarget(at: point) != nil
    }

    /// A diagram's single tap (open its source) waits to see whether it's a double tap (full screen).
    /// Checkboxes and images don't wait.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        guard let textView, gestureRecognizer === textView.taskTapRecognizer else { return false }
        return other === textView.richBlockDoubleTapRecognizer && touchIsOnRichBlock
    }
}
/// The "/" menu's block types in a popover (iPad).
final class BlockMenuViewController: UITableViewController, UIPopoverPresentationControllerDelegate {
    let choose: (MarkdownEditingCommands.BlockInsert) -> Void
    let kinds = MarkdownEditingCommands.BlockInsert.allCases
    private(set) var selectedIndex: Int = 0

    init(choose: @escaping (MarkdownEditingCommands.BlockInsert) -> Void) {
        self.choose = choose
        super.init(style: .plain)
        preferredContentSize = CGSize(width: 240, height: CGFloat(kinds.count) * 44)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "block")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        selectRow(at: selectedIndex, scrollPosition: .none)
    }

    func selectRow(at index: Int, scrollPosition: UITableView.ScrollPosition = .middle) {
        guard !kinds.isEmpty else { return }
        let clamped = max(0, min(kinds.count - 1, index))
        selectedIndex = clamped
        let indexPath = IndexPath(row: clamped, section: 0)
        tableView.selectRow(at: indexPath, animated: false, scrollPosition: scrollPosition)
    }

    func selectNext() {
        guard !kinds.isEmpty else { return }
        let next = (selectedIndex + 1) % kinds.count
        selectRow(at: next)
    }

    func selectPrevious() {
        guard !kinds.isEmpty else { return }
        let prev = (selectedIndex - 1 + kinds.count) % kinds.count
        selectRow(at: prev)
    }

    func chooseSelected() {
        guard kinds.indices.contains(selectedIndex) else { return }
        choose(kinds[selectedIndex])
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        kinds.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "block", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = kinds[indexPath.row].title
        content.image = UIImage(systemName: kinds[indexPath.row].symbolName)
        cell.contentConfiguration = content
        cell.hoverStyle = UIHoverStyle(effect: .highlight)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        selectedIndex = indexPath.row
        choose(kinds[indexPath.row])
    }

    /// Stay a popover on every size class.
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}

/// The "/" menu's block types as a scrolling row of glass chips above the keyboard (iPhone).
private final class BlockMenuBar: GlassAccessoryBar {
    init(choose: @escaping (MarkdownEditingCommands.BlockInsert) -> Void, close: @escaping () -> Void) {
        let chips = MarkdownEditingCommands.BlockInsert.allCases.map { kind -> UIView in
            var configuration = UIButton.Configuration.glass()
            configuration.title = kind.title
            configuration.image = UIImage(systemName: kind.symbolName)
            configuration.imagePadding = 6
            configuration.cornerStyle = .capsule
            configuration.baseForegroundColor = .label
            let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in choose(kind) })
            button.isPointerInteractionEnabled = true
            return button
        }
        let closeButton = GlassAccessoryBar.trailingButton(symbol: "xmark", label: "Close Block Menu",
                                                           action: UIAction { _ in close() })
        closeButton.isPointerInteractionEnabled = true
        super.init(items: chips, trailing: closeButton, groupedInCapsule: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// A subtle, circular '+' insert button overlay displayed when the caret rests idle on an empty line.
final class InsertAffordanceButton: UIButton {
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)

        var config = UIButton.Configuration.plain()
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        config.image = UIImage(systemName: "plus", withConfiguration: symbolConfig)
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = .zero
        configuration = config

        backgroundColor = .quaternarySystemFill
        layer.cornerRadius = 12
        layer.masksToBounds = true

        isPointerInteractionEnabled = true
        accessibilityLabel = "Insert block"
        accessibilityTraits = [.button]
        accessibilityIdentifier = "EmptyLineInsertButton"
        accessibilityHint = "Double-tap to insert a block or media"
        isAccessibilityElement = false
        alpha = 0
        isHidden = true

        // `.primaryActionTriggered` alone: a tap sends it as well as `.touchUpInside`, so registering
        // both ran the action twice
        addAction(UIAction { [weak self] _ in self?.action() }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Expands the hit target from the 24×24 visual frame to the standard Apple HIG minimum 44×44 pt.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let minSize: CGFloat = 44
        let dx = max(0, (minSize - bounds.width) / 2)
        let dy = max(0, (minSize - bounds.height) / 2)
        let expanded = bounds.insetBy(dx: -dx, dy: -dy)
        return expanded.contains(point)
    }

    override func accessibilityActivate() -> Bool {
        action()
        return true
    }

    /// Shown, or fading in.
    var isShowing: Bool { !isHidden && alpha > 0 }

    /// Moves the circle without disturbing a running scale: `frame` is undefined while the
    /// transform isn't the identity.
    func place(in frame: CGRect) {
        bounds = CGRect(origin: .zero, size: frame.size)
        center = CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Appears after a pause on an empty line (#396): fades in while growing from just under full
    /// size, on the chrome spring (`SwashMotion`); a fade alone with Reduce Motion. From the current
    /// state, so a hide part-way through simply stops it.
    func fadeIn() {
        isAccessibilityElement = true
        if isHidden || alpha == 0 {
            isHidden = false
            alpha = 0
            if !SwashMotion.reduceMotion {
                transform = CGAffineTransform(scaleX: SwashMotion.enteringScale, y: SwashMotion.enteringScale)
            }
        }
        SwashMotion.animate {
            self.alpha = 1
            self.transform = .identity
        }
    }

    /// Fades out the way it came in. The text view hides it at once instead whenever the person
    /// types, moves the caret or scrolls (`hideImmediate`), so it never lingers over new text.
    func fadeOut() {
        isAccessibilityElement = false
        let reduceMotion = SwashMotion.reduceMotion
        SwashMotion.animate({
            self.alpha = 0
            if !reduceMotion {
                self.transform = CGAffineTransform(scaleX: SwashMotion.enteringScale, y: SwashMotion.enteringScale)
            }
        }, completion: { _ in
            if self.alpha == 0 {
                self.isHidden = true
                self.transform = .identity
            }
        })
    }

    func hideImmediate() {
        layer.removeAllAnimations()
        isAccessibilityElement = false
        alpha = 0
        transform = .identity
        isHidden = true
    }
}
#endif
