//
//  AgentBridge.swift
//  Swash
//
//  Runs an in-process Streamable HTTP MCP server on 127.0.0.1 so AI agents (Antigravity,
//  Claude Code, Cursor, etc.) can read and edit open documents directly without an external
//  bridge process. Off by default: Settings › Agents turns it on. Server lifecycle, settings
//  persistence, and target routing are PixerateCore's (`MCPAppBridge`); this file supplies
//  Swash's configuration, tool catalogue, and Markdown document bindings.
//

#if os(macOS)
import Foundation
import Observation
import PixerateCore
import SwiftUI

/// Hosts the local Streamable HTTP MCP server and routes tool calls to open documents.
@MainActor
@Observable
final class AgentBridge {
    static let shared = AgentBridge()

    /// Underlying `PixerateCore` bridge owning the HTTP server, `UserDefaults` settings, and
    /// `MCPToolRouter` target lifecycle.
    let mcp: MCPAppBridge

    /// A document-less, editable session whose registry is the full tool catalogue: `tools/list`
    /// must not depend on which documents are open (GOTCHAS #88).
    @ObservationIgnored private let catalog = AgentDocumentSession()

    private init() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        mcp = MCPAppBridge(
            configuration: .init(
                serverName: "swash",
                displayName: "Swash",
                serverVersion: version,
                defaultPort: 4478,
                legacyDefaultPort: 4477,
                singular: "document",
                listToolDescription: "Lists the Markdown documents currently open in Swash, most recently active first, with their id, name, flavor, and readOnly status. Pass an id or name as the `document` argument of any other tool.",
                noTargetsMessage: "No documents are open in Swash. Open a Markdown document first.",
                unauthorizedMessage: "Unauthorized: send \"Authorization: Bearer <token>\" with the token from Swash Settings › Agents.",
                logSubsystem: "com.pixerate.Swash"
            ),
            catalog: catalog.registry
        )
    }

    /// Starts the MCP server at app launch when enabled in Settings.
    func startIfEnabled() {
        mcp.startIfEnabled()
    }

    /// Starts serving a document's tools and makes it the default document.
    func attach(_ session: AgentDocumentSession) {
        mcp.attach(session.target)
    }

    /// Makes a document the default target for tool calls (its window became active).
    func activate(_ session: AgentDocumentSession) {
        mcp.activate(session.target)
    }

    /// Stops serving a document's tools.
    func detach(_ session: AgentDocumentSession) {
        session.removeAllAgents()
        mcp.detach(session.target)
        if mcp.targetCount == 0 {
            WritingPartnerActiveVoice.shared.documentFlavor = nil
        }
    }
}

/// Serves a document view's text to agents while it is shown: reads go to the live editor (or
/// the document when no editor is attached), and writes go through `SwashEditorController`, so
/// each one is a single undo step (GOTCHAS #10).
struct AgentToolsHookup: ViewModifier {
    @Binding var text: String
    let editor: SwashEditorController
    let name: String
    let readOnlyReason: String?
    let flavor: MarkdownFlavor
    var documentID: URL? = nil
    /// The document's agent session, owned by the view so Pixie's chat uses the same tools.
    let session: AgentDocumentSession
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content
            .onAppear {
                configure()
                AgentBridge.shared.attach(session)
            }
            .onDisappear {
                editor.agentCarets = nil
                editor.onUserRawEdit = nil
                AgentBridge.shared.detach(session)
            }
            .onChange(of: appearsActive) { _, active in
                if active { AgentBridge.shared.activate(session) }
            }
            .onChange(of: documentID) {
                session.removeAllAgents()
                editor.onUserRawEdit = nil
                configure()
            }
            .onChange(of: name) { configure() }
            .onChange(of: readOnlyReason) { configure() }
            .onChange(of: flavor) { configure() }
    }

    private func configure() {
        let text = $text
        let editor = editor
        let session = session
        let attached = { editor.textView?.window != nil }
        editor.agentCarets = session.carets
        session.readMarkdown = { (attached() ? editor.currentRawText : nil) ?? text.wrappedValue }
        session.readSelection = { attached() ? editor.currentRawSelection : nil }
        // Agents keep their own selections: their edits map the user's caret instead of moving it.
        session.applyEdit = { newText, edits, actionName in
            let editTuples = edits.map { (range: $0.range, replacementLength: $0.newLength) }
            if !editor.applyAgentEdit(newText: newText, edits: editTuples, actionName: actionName) {
                text.wrappedValue = newText
            }
        }
        // Report the user's edits (exactly, per keystroke) only once an agent has a selection to
        // keep in place; before that the session diffs the text when a tool next reads it. Weak:
        // the session's closures hold the editor, and the editor holds `onUserRawEdit`.
        let reportUserEdits = { [weak session, weak editor] in
            guard let editor, let session, editor.onUserRawEdit == nil else { return }
            editor.onUserRawEdit = { [weak session] range, newLength, newText in
                session?.noteUserEdit(range: range, newLength: newLength, newMarkdown: newText)
            }
        }
        session.onAgentsAppeared = reportUserEdits
        if session.hasAgents { reportUserEdits() }
        session.readOnlyReason = readOnlyReason
        session.flavor = flavor
        session.name = name
        if attached() || WritingPartnerActiveVoice.shared.documentFlavor == nil {
            WritingPartnerActiveVoice.shared.documentFlavor = flavor
        }
    }
}
#endif
