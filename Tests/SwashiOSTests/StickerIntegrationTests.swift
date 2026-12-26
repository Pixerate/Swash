import Foundation
import PixerateStickers
import SwiftUI
import UIKit
import XCTest
@testable import Swash

@MainActor
final class StickerIntegrationTests: XCTestCase {
    func testStickerCatalogMatchesEmbeddedExtension() throws {
        let plugInsURL = Bundle.main.builtInPlugInsURL
        let stickersAppex = plugInsURL?.appendingPathComponent("SwashStickers.appex")
        let hasAppex = stickersAppex.map { FileManager.default.fileExists(atPath: $0.path) } ?? false

        if StickerCatalog.isAvailable {
            XCTAssertTrue(hasAppex, "SwashStickers.appex must be embedded when proprietary stickers are bundled")
            XCTAssertFalse(StickerCatalog.sets.isEmpty, "StickerCatalog.sets should not be empty when available")

            let expectedSets: [StickerSetID] = [.swash, .pixerate, .slopMachine, .uchiage]
            let stickers = StickerCatalog.stickers(in: expectedSets)
            XCTAssertFalse(stickers.isEmpty, "Configured sticker sets should contain stickers")

            let first = try XCTUnwrap(stickers.first)
            XCTAssertNotNil(first.uiImage(variant: .light, dimension: StickerPixelSize.small.rawValue))

            let appexBundle = try XCTUnwrap(stickersAppex.flatMap { Bundle(url: $0) })
            XCTAssertEqual(appexBundle.bundleIdentifier, "com.pixerate.Swash.Stickers")
            let extDict = appexBundle.infoDictionary?["NSExtension"] as? [String: Any]
            XCTAssertEqual(extDict?["NSExtensionPointIdentifier"] as? String, "com.apple.message-payload-provider")
            XCTAssertNotNil(extDict?["NSExtensionPrincipalClass"] as? String)

            // Verify StickerSetsSection hosts cleanly in a window
            let host = UIHostingController(rootView: Form { StickerSetsSection() })
            host.loadViewIfNeeded()
            XCTAssertNotNil(host.view)
        } else {
            XCTAssertFalse(hasAppex, "SwashStickers.appex must not be embedded in open-source stub builds")
            XCTAssertTrue(StickerCatalog.sets.isEmpty, "Stub StickerCatalog.sets must be empty")
        }
    }
}
