//
//  WritingPartnerStyleTests.swift
//  SwashiOSTests
//
//  Settings › Writing › Partner style lists every text treatment the adopted Flair release offers
//  (GOTCHAS #179), with ribbon curl the default and first, and a stored style
//  Flair no longer offers shown and played as ribbon curl.
//

import FlairEffects
import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class WritingPartnerStyleTests: XCTestCase {
    func testDefaultIsRibbonCurl() {
        XCTAssertEqual(WritingPartnerDefaults.defaultStyle, "ribbon-curl")
        XCTAssertNotNil(FlairTextTreatments.treatment(id: WritingPartnerDefaults.defaultStyle),
                        "the adopted Flair release must still offer ribbon curl, the partner's default")
        XCTAssertEqual(WritingPartnerStyles.all().first?.id, "ribbon-curl")
    }

    func testPickerListsEveryFlairTreatment() {
        let offered = FlairTextTreatments.all.map(\.id)
        let listed = WritingPartnerStyles.all().map(\.id)
        XCTAssertFalse(offered.isEmpty)
        XCTAssertEqual(listed.count, offered.count, "each treatment once")
        XCTAssertEqual(Set(listed), Set(offered), "every treatment Flair offers is in the picker")
        // Each one is a choice that sticks and has a name to show
        for treatment in FlairTextTreatments.all {
            XCTAssertEqual(WritingPartnerStyles.resolved(treatment.id), treatment.id)
            XCTAssertFalse(treatment.name.isEmpty, treatment.id)
        }
    }

    func testStyleFlairNoLongerOffersFallsBackToRibbonCurl() {
        XCTAssertEqual(WritingPartnerStyles.resolved("a-style-flair-retired"), "ribbon-curl")
        XCTAssertEqual(WritingPartnerStyles.resolved(nil), "ribbon-curl")
        XCTAssertEqual(WritingPartnerStyles.resolved(""), "ribbon-curl")
        XCTAssertEqual(WritingPartnerStyles.treatment("a-style-flair-retired")?.id, "ribbon-curl")

        var stored = "a-style-flair-retired"
        let selection = WritingPartnerStyles.selection(.init(get: { stored }, set: { stored = $0 }))
        XCTAssertEqual(selection.wrappedValue, "ribbon-curl", "the picker shows the default, not a blank")
        selection.wrappedValue = "soft-sweep"
        XCTAssertEqual(stored, "soft-sweep")

        // The partner itself plays it as ribbon curl too
        XCTAssertEqual(IOSWritingPartnerOverlay.look(id: "a-style-flair-retired", traits: UITraitCollection(userInterfaceStyle: .light))?.id,
                       "ribbon-curl")
    }
}
