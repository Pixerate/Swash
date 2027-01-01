import Foundation
import PixerateCore
import PixieKit
@testable import SwashPixie
import Testing

@MainActor
@Suite("SwashPixie Discovery")
struct SwashPixieDiscoveryTests {
    @Test func discoveryHostStaysUnderMaxClientToolsAndExposesDiscovery() throws {
        let registry = ToolRegistry()
        try registry.register(AgentToolProvider(
            id: "swash-doc",
            title: "Document",
            tools: [
                AgentTool(
                    name: "read_document",
                    description: "Reads the Markdown document.",
                    inputSchema: ["type": "object", "properties": [:]],
                    annotations: ToolAnnotations(readOnlyHint: true),
                    handler: { _, _ in .text("hello") }
                ),
                AgentTool(
                    name: "replace_range",
                    description: "Replaces a range of text.",
                    inputSchema: ["type": "object", "properties": [:]],
                    handler: { _, _ in .text("ok") }
                ),
            ]
        ))
        let doc = SwashPixieDocument(
            registry: registry,
            markdown: { "# Notes" },
            selection: { nil },
            flavor: { "github" },
            readOnlyReason: { nil },
            name: { "Notes.md" }
        )
        let host = PixieSwashHost(document: doc)
        let discovery = PixieSwashModel.makeDiscoveryHost(inner: host)
        let names = discovery.listTools().map(\.name)
        #expect(names.count <= 120)
        #expect(names.contains("list_toolsets"))
        #expect(names.contains("search_tools"))
        #expect(names.contains("enable_tools"))
        #expect(names.contains("disable_tools"))
        #expect(names.contains("swash-doc__read_document"))
        #expect(names.contains("swash-doc__replace_range"))
    }
}
