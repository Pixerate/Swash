import Foundation
import PixerateCore
import PixieKit
@testable import SwashPixie
import Testing

@MainActor
@Suite("SwashPixie Discovery")
struct SwashPixieDiscoveryTests {
    @Test func discoveryHostStaysUnderMaxClientToolsAndExposesRealRegistry() {
        let session = AgentDocumentSession()
        session.name = "Notes.md"
        session.readMarkdown = { "# Notes" }
        session.readSelection = { nil }
        let doc = SwashPixieDocument(
            registry: session.registry,
            markdown: { session.readMarkdown() },
            selection: { session.readSelection() },
            flavor: { session.flavor == .slack ? "slack" : "github" },
            readOnlyReason: { session.readOnlyReason },
            name: { session.name }
        )
        let host = PixieSwashHost(document: doc)
        let discovery = PixieSwashModel.makeDiscoveryHost(inner: host)
        let realToolNames = session.registry.listTools().map(\.name)
        let names = discovery.listTools().map(\.name)

        #expect(realToolNames.count >= 10)
        #expect(names.count <= 120)
        #expect(names.contains("list_toolsets"))
        #expect(names.contains("search_tools"))
        #expect(names.contains("enable_tools"))
        #expect(names.contains("disable_tools"))
        for toolName in realToolNames {
            #expect(names.contains(toolName), "Missing real Swash tool: \(toolName)")
        }
    }
}
