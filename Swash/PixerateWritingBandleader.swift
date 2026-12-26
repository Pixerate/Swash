//
//  PixerateWritingBandleader.swift
//  Swash
//
//  The Pixerate bandleader provider (#101): calls `POST /api/agent/text-lead` through `PixerateAccess.post`
//  (GOTCHAS #77) when the person pauses while writing.
//
//  Handles a Basic plan (Pro required), `429` (rate-limited) and sign-out quietly, falling back to None.
//  Testable with a mock network layer so contributors don't need an account.
//

import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PixerateAccount
import PixerateStore
import os

/// Why a pause got no answer from Pixerate. Never the text: only the outcome, so a silent
/// fallback can be told apart in Console (`subsystem:com.pixerate.Swash category:WritingPartner`).
nonisolated private let partnerLogger = Logger(subsystem: "com.pixerate.Swash", category: "WritingPartner")

nonisolated final class PixerateWritingBandleader: WritingBandleader, @unchecked Sendable {
    var provider: WritingPartnerProvider { .pixerate }

    typealias PostHandler = @Sendable (_ path: String, _ body: Data) async throws -> Data
    typealias TeamIdProvider = @Sendable () -> String?

    private let postHandler: PostHandler?
    private let teamIdProvider: TeamIdProvider?

    init(
        postHandler: PostHandler? = nil,
        teamIdProvider: TeamIdProvider? = nil
    ) {
        self.postHandler = postHandler
        self.teamIdProvider = teamIdProvider
    }

    /// How long a pause waits for Pixerate before the on-device partner takes the pause instead
    /// (`WritingBandleaderFactory.leadWithFallback`): long enough for a slow network, short enough
    /// that a dropped connection doesn't leave the person waiting (#109).
    static let leadTimeout: TimeInterval = 6
    /// Ghostwrite runs a rewrite alongside the bandleader (server budget 4.5 s), so it gets a bit
    /// more headroom before falling back to on-device Copyedit.
    static let ghostwriteLeadTimeout: TimeInterval = 8

    func lead(request: JazzTextLeadRequest) async throws -> JazzTextLeadResponse? {
        var req = request
        // English dialect is local-only for now (spell checker + Apple Intelligence): leave the
        // English language field nil in requests to pixerate.com so no extra locale data leaves device.
        if let lang = req.language, let dialect = EnglishDialect(rawValue: lang), dialect != .automatic {
            req.language = nil
        }
        // v1 POST /api/agent/text-lead must not include "feedback": the server routes any body
        // containing "feedback" to v2, which rejects v1 payloads with HTTP 400. Feedback is sent
        // separately to POST /api/agent/text-feedback via `reportFeedback(_:)`.
        req.feedback = nil
        if req.teamId == nil {
            if let teamId = teamIdProvider?() {
                req.teamId = teamId
            } else if postHandler == nil {
                req.teamId = await MainActor.run { PixerateAccess.shared.account.activeTeam?.id }
            }
        }

        let body: Data
        do {
            let encoder = JSONEncoder()
            body = try encoder.encode(req)
        } catch {
            return nil
        }

        let timeout = req.engagementMode == .ghostwrite ? Self.ghostwriteLeadTimeout : Self.leadTimeout
        let responseData: Data
        do {
            if let postHandler {
                responseData = try await postHandler("/api/agent/text-lead", body)
            } else {
                responseData = try await PixerateAccess.shared.post(path: "/api/agent/text-lead", body: body,
                                                                    timeout: timeout)
            }
        } catch PixerateRefusal.subscriptionRequired {
            // Needs Pixerate Pro: handled quietly, falling back to None
            partnerLogger.notice("text-lead refused: subscription required")
            return nil
        } catch PixerateRefusal.rateLimited {
            // 429: handled quietly, falling back to None
            partnerLogger.notice("text-lead refused: rate limited")
            return nil
        } catch PixerateRefusal.signedOut {
            // Signed out (401), or neither signed in nor an App Store customer session: Swash Pro can
            // show as unlocked from the offline fallback with no session to send requests with
            partnerLogger.notice("text-lead not sent: no Pixerate account or App Store customer session")
            return nil
        } catch PixerateRefusal.featureOff {
            // Feature disabled: handled quietly
            partnerLogger.notice("text-lead not sent: feature off")
            return nil
        } catch {
            // Any other server or connection failure: fall back quietly to None
            partnerLogger.notice("text-lead failed: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }

        do {
            let decoder = JSONDecoder()
            return try decoder.decode(JazzTextLeadResponse.self, from: responseData)
        } catch {
            partnerLogger.notice("text-lead response didn't decode")
            return nil
        }
    }

    func reportFeedback(_ request: JazzTextFeedbackRequest) async {
        var req = request
        // What Apple Intelligence suggested was never sent to Pixerate, and neither is what became of it
        req.items.removeAll { $0.suggestionId.hasPrefix(JazzTextSuggestion.onDeviceIdPrefix) }
        guard !req.items.isEmpty else { return }
        if req.teamId == nil {
            if let teamId = teamIdProvider?() {
                req.teamId = teamId
            } else if postHandler == nil {
                req.teamId = await MainActor.run { PixerateAccess.shared.account.activeTeam?.id }
            }
        }

        let body: Data
        do {
            let encoder = JSONEncoder()
            body = try encoder.encode(req)
        } catch {
            return
        }

        do {
            if let postHandler {
                _ = try await postHandler("/api/agent/text-feedback", body)
            } else {
                _ = try await PixerateAccess.shared.post(path: "/api/agent/text-feedback", body: body)
            }
        } catch {
            // Feedback is best-effort; ignore refusal or offline errors quietly.
        }
    }
}

extension WritingBandleaderFactory {
    static func installPixerateBandleader() {
        makePixerateBandleader = { PixerateWritingBandleader() }
        isPixerateAvailable = { MainActor.assumeIsolated { PixerateAccess.shared.isSubscribed } }
        // Words the person taught their spelling dictionary are never flagged or changed (#317)
        BandleaderSessionMemory.isInPersonalDictionary = { word in
            #if os(macOS)
            NSSpellChecker.shared.hasLearnedWord(word)
            #else
            UITextChecker.hasLearnedWord(word)
            #endif
        }
    }
}
