# External Editing: Design

Swash as the editor for Markdown that lives somewhere else. Another app (a web page, a browser textarea, a native app, a script) hands Swash a piece of text, Swash opens it in its own window, and edits flow back to that app live, in both directions. Swash defines one small protocol so that any app can plug in.

**Status:** proposal. Tracking issue: #439. Related: #418 (open Pixerate documents in Swash and send changes back).

## Why

Most text people write on the web is Markdown typed into a small box: issue and task descriptions, comments, pull requests, wiki pages. Those boxes have none of Swash's writing aids, outline, find, flavours or writing partner, and they lose work when a tab closes. Tools such as GhostText and Firenvim show that people want to edit browser text in a real editor. Swash is a good fit because the text in those boxes is usually Markdown already.

## Use cases

1. **Any textarea.** A browser extension adds "Edit in Swash" to text fields on any site. The page shows each change as you type in Swash.
2. **Apps that opt in.** A web app adds an "Edit in Swash" button to a field it owns, for example a task description. It gets a better experience than the generic extension: proper Markdown in and out, image upload, and a clear "Editing in Swash" state in its own UI.
3. **Hosted documents.** Swash opens a document held by a service, such as a Pixerate document (#418), edits it, and saves back with conflict checks. This also works on iPhone and iPad, and keeps working after the browser tab closes.
4. **Later:** Swash as `$EDITOR` (`swash --wait`), and a Shortcuts action "Edit Text in Swash" that returns the edited text.

## Non-goals

- Real-time co-editing where both sides type into the same text at once. One side holds the text at a time (see [Who can type](#who-can-type)), so there is no OT or CRDT.
- Hosting content. Swash never stores linked text anywhere except a local recovery draft.
- Formats other than Markdown and plain text.

## Concepts

| Term | Meaning |
| --- | --- |
| **Host** | The app that owns the text and decides when it is saved: a web page, an extension acting for a page, a native app or a service. |
| **Link session** | One piece of host text open in one Swash window. Has an id, a title, the host's identity, a revision number and a connection state. |
| **Linked document** | A Swash window whose `SwashDocument` is not backed by a file. Saving sends the text to the host instead of writing to disk. |
| **Local link** | The host pushes text to Swash over a loopback WebSocket. Only while the host is running. macOS first. |
| **Remote provider** | Swash pulls text from the host's HTTP API and saves back with version checks. Independent of any browser tab. Works on iOS. |

## Architecture

```
 Browser page ──(extension)──┐
 Native app ─────────────────┤ Local link: ws://127.0.0.1:<port>/link ──┐
 GhostText-compatible ext. ──┘ (also GhostText on :4001, phase 1)      │
                                                                        ▼
                                                      LinkSessionStore ─► Linked document window
                                                                        ▲   (ContentView on a Binding)
 Web app "Edit in Swash" ── swash://link?… ── Remote provider (HTTPS + SSE)┘
```

Both transports end in the same `LinkSession` model and the same window. The difference is only where the text comes from and where saves go.

### Linked documents in Swash

`ContentView` already works without `DocumentGroup`. Folder windows host it on `Binding<SwashDocument>` from `FolderWorkspace` (`FolderWindowView.swift`), which does its own saving and conflict checks. Linked documents follow the same pattern:

- **`LinkSession`** (`@Observable`, main actor): `id`, `host` (name, origin or bundle id, icon), `title`, `sourceURL`, `document: SwashDocument`, `revision`, `connection` (`connected`, `reconnecting`, `disconnected`, `closedByHost`), `saveMode` (`live` or `explicit`), `capabilities`.
- **`LinkSessionStore`** owns sessions, routes transport messages to them, and keeps a recovery draft of each in Application Support. Drafts are restored at launch and offered as "Save a Copy…" if the host is gone.
- **macOS:** a `WindowGroup("Linked Text", for: LinkSession.ID.self)`. **iOS/iPadOS:** a `WindowGroup` scene beside the `DocumentGroup`. iPad opens it as its own window; iPhone shows it as the active scene.
- **Toolbar:** a link badge with the host name and connection state, **Save to {host}** (explicit mode only), **Disconnect**, and **Save a Copy…** (write a `.md` file). The window title is the host's title, for example "Task description — {site}".
- **Incoming edits** go through the same path as agent edits (`SwashEditorController.applyAgentEdit` on macOS) with origin `link:<client>`. That path applies a minimal prefix and suffix diff, maps the user's selection, keeps one undo step per change, and does not echo the edit back. iOS needs the same entry point. Today it has only `applyPartnerEdit`.
- **Outgoing edits** come from `onUserRawEdit` (today wired only when an agent attaches), coalesced to about one message every 100 ms.
- **Flavour:** the host may name one (`github`, `commonMark`, `slack`). Otherwise Swash detects it, as for files.
- **Agents and the writing partner:** a linked document registers as an MCP target like any other window, so agent tools work on it unchanged. A host can mark a session `noAI`. Swash then hides the writing partner and refuses agent writes (using the existing `readOnlyReason` path) for that window.
- **Settings › Other Apps:** turn local links on or off, list paired sites and apps with Revoke, and turn GhostText compatibility on or off.

The work to add a document that is not backed by a file is the riskiest part of the design. Prototype it first.

### Who can type

Only one side edits at a time:

- When Swash opens a session, it holds the text. The host shows its field as a read-only mirror that updates live, with an "Editing in Swash" banner and a **Take back** button.
- **Take back** (or the host closing the session) ends the session. Swash keeps the window open, read-only, with "Returned to {host}" and **Save a Copy…**.
- Changes from the side that does not hold the text should not happen, but can arrive in a race at handover. They are applied as a minimal diff with the selection mapped, like an agent edit. Every change carries `base`, the last revision its sender saw. A change whose `base` is stale is applied the same way and the receiver replies with its full text, so both sides converge on one text.

Plain textareas reached through the generic extension cannot always be made read-only. There, the last change wins and the extension warns the user if the page edits the field while it is linked.

### Offsets

All offsets are **UTF-16 code units**, the unit used by both JavaScript strings and `NSString`. Ranges are half-open `[from, to)`. Edits never split a surrogate pair. PixerateCore's `diffText` and `MarkdownTextEdit.minimal` already guarantee this.

## Local link protocol

### Phase 1: GhostText compatibility

GhostText already has browser extensions for Chrome, Firefox and Safari, and a simple public protocol ([`PROTOCOL.md`](https://github.com/fregante/GhostText/blob/main/PROTOCOL.md), version 1). Implementing its server side gets Swash working in any textarea with no extension of our own, which is enough to test the experience.

- **Discovery:** the extension sends `GET /` to `localhost` on the configured port (default 4001). The server answers `200`, `application/json`, `{"ProtocolVersion": 1, "WebSocketPort": <port>}`. The WebSocket port may differ from the HTTP port.
- **Connection:** the extension opens `ws://localhost:<WebSocketPort>/` and sends first, straight after connecting.
- **Extension → server:** `{"title", "url", "syntax", "text", "selections": [{"start", "end"}]}` with the **whole text** every time. `url` is the page's host, though examples show a full URL. `syntax` is unused.
- **Server → extension:** `text`, `selections` or both, at least one. Swash always sends the whole text.
- **Offsets:** 0-indexed UTF-16 code units, the same as Swash Link.
- **Timing and closing:** the server should debounce its changes. Either side can close at any time. The server sends one last change before closing when the user is done, so no edit is lost.
- **Not covered by the protocol:** authentication, Origin checks, version negotiation beyond `ProtocolVersion`, several connections at once, and which side wins when both change.

The extension connects to `localhost`, which may resolve to `::1`, so Swash listens on both `127.0.0.1` and `[::1]` for this port. The protocol has no authentication, and an ordinary web page can open a WebSocket to `localhost` too (see [Why the extension](#why-the-extension-and-not-the-page-directly)). Swash therefore accepts a WebSocket only from a browser-extension origin (`chrome-extension://`, `moz-extension://`, `safari-web-extension://`), and asks once per site (the origin in `url`) before opening a window. It is off by default and turned on in Settings › Other Apps. Port 4001 is shared with other GhostText-compatible editors, so if it is taken Swash says so in Settings and does not compete for it.

### Phase 2: Swash Link v1

A WebSocket at `ws://127.0.0.1:<port>/link` on the same loopback listener as the agent bridge (port 4478 by default). It has its own on/off setting, separate from Agents. Messages are JSON objects with a `type`.

| Direction | `type` | Fields |
| --- | --- | --- |
| host → Swash | `hello` | `protocol: 1`, `client: {name, origin?, bundleId?}`, `token?` |
| Swash → host | `welcome` | `protocol`, `paired: Bool`, `limits: {maxBytes}` |
| Swash → host | `paired` | `token`: sent after the user approves the pairing prompt. The host stores it. |
| host → Swash | `open` | `id`, `title`, `sourceURL?`, `text`, `selection?`, `flavor?`, `saveMode: live\|explicit`, `capabilities: {upload?, takeBack?}`, `noAI?` |
| Swash → host | `opened` | `id`, `revision` |
| both | `change` | `id`, `revision`, `base`, either `edits: [{from, to, text}]` or `text` (full replace) |
| both | `selection` | `id`, `ranges: [{from, to}]` (optional, for showing the caret in the mirror) |
| Swash → host | `save` | `id`, `revision`: the user pressed ⌘S in explicit mode |
| host → Swash | `saved` | `id`, `revision`, `error?` |
| Swash → host | `upload` | `id`, `requestId`, `name`, `mimeType`, `data` (base64), only if `capabilities.upload` |
| host → Swash | `uploaded` | `requestId`, `url` or `error` |
| both | `close` | `id`, `reason: user\|takenBack\|hostClosed\|error` |
| both | `ping` / `pong` | keep-alive every 20 s |

Rules:

- Swash answers every message from an unpaired client except `hello` with `close` (`reason: error`). Pairing asks the user in Swash: "Allow {name} ({origin}) to open text in Swash?". Swash rate-limits prompts per origin and remembers a refusal for the session.
- `token` is a random 256-bit value stored in the Keychain by Swash, per client. Settings can revoke it.
- If the connection drops, Swash keeps the window and the text, shows "Disconnected", and waits for an `open` with the same `id` to resume. It then sends its full text as a `change`.
- Messages are limited to 4 MB, the same as the agent bridge.

### Why the extension, and not the page directly

A web page can open `ws://localhost` itself. Chrome's [Local Network Access](https://developer.chrome.com/blog/local-network-access) (LNA) asks the user before a public site reaches loopback or private addresses. The permission is `local-network-access` in the Permissions API, and the prompt shipped in Chrome 142 for `fetch` and frames. Chrome's post (June 2025, updated September 2025) listed WebSockets as not yet covered. Chromestatus has since added them:

- The [main LNA entry](https://chromestatus.com/feature/5152728072060928) says Chrome 147 extends the restrictions to WebSocket and WebTransport connections, and lists a rollout step at 147.
- [LNA restrictions for WebSockets](https://chromestatus.com/feature/5197681148428288) targets Chrome 147 on desktop and Android. Its status still reads "Proposed" (last updated March 2026), so the entries don't fully agree on whether it has shipped. A [third-party post](https://localtonet.com/blog/chrome-local-network-access-apis-websockets) (updated December 2026) says it is enforced from 147.
- [`targetAddressSpace` for WebSockets](https://chromestatus.com/feature/4779920606756864), planned for Chrome 154, lets a secure page mark a `ws://` connection to a hostname as local, the same as `fetch` already can. That is how such a page gets past mixed-content blocking. The user must still grant the permission.

Either way:

- **Swash cannot rely on the browser to keep pages out.** Firefox and Safari don't gate it, and older Chrome versions don't either. The Origin check before the upgrade, and pairing, are what refuse an ordinary page.
- **A direct page connection is awkward.** Where LNA applies, each site needs the user to grant a browser permission as well as Swash's pairing prompt, and a page that reaches Swash by a hostname rather than `localhost` would need `targetAddressSpace`, which only arrives in Chrome 154.
- **Pages can't be identified reliably to the user** from a raw connection.

So web pages reach Swash either through the **Swash extension** (which talks to the page with `postMessage` and to Swash over loopback) or through a **remote provider**. The LNA post doesn't say how it treats extensions, so check this when building the extension. Safari's extension can skip loopback entirely and use native messaging to the app it ships in.

A small JavaScript client, `swash-link`, gives web apps one API: `swashLink.edit({id, title, getText, setText, setReadOnly, upload?})`. It uses the extension if it is installed and falls back to a remote-provider launch if the app supports one.

## Remote provider protocol

For hosts with a server. The host's page opens a `swash://` link. Swash then talks to the host's HTTPS API directly.

- **Discovery:** `GET {base}/.well-known/swash-link` returns `{version: 1, auth: {type: "grant" | "oauth", tokenURL?, authorizeURL?}, capabilities: {events?, upload?, presence?}}`.
- **Launch:** `swash://link?provider={base}&resource={path}&grant={code}`. `grant` is a single-use code that expires in 60 seconds and is bound to that resource. Swash exchanges it at `tokenURL` for a scoped token. The link never carries text or a long-lived token. Hosts in the Pixerate family can use the Pixerate account Swash is already signed in to (`PixerateAccess`) instead of a grant.
- **Read:** `GET {resource}` → `text/markdown`, `ETag`, optional `X-Swash-Title`, `X-Swash-Flavor`.
- **Write:** `PUT {resource}` with `If-Match: <etag>` → `200` with the new `ETag`, or `409` with the current text and `ETag`. A 409 shows the conflict sheet planned in #418 (Keep Mine, Use Theirs, Cancel), never a silent overwrite. In live mode Swash PUTs after a pause in typing (about 1 s) and on window close.
- **Events (optional):** `GET {resource}/events` is an SSE stream of `{etag, text?}` so the window updates when someone else changes the text.
- **Presence (optional):** `PUT {resource}/presence` with `{editing: true}` and a heartbeat. The host's UI can then show "Editing in Swash" and make its own field read-only for other viewers.

#418 already uses this shape (`GET`/`PUT` with `If-Match` and 409) but saves the result as a local file with front matter. The two can coexist: #418 can ship first as it stands, and Pixerate documents can later also be published through a provider descriptor so they open as linked documents.

## Security and privacy

- Loopback only: `127.0.0.1`, plus `[::1]`, which the GhostText port needs because clients connect to `localhost`. The existing Host-header checks still apply.
- Origin allow-list per route: `/mcp` keeps refusing browser origins. `/link` and the GhostText port accept only extension origins and paired native clients, and refuse ordinary web origins before the WebSocket upgrade.
- Pairing tokens are per client, in the Keychain, revocable, and compared in constant time.
- `swash://link` links are treated as untrusted. They need a valid single-use grant, and a provider Swash has not seen before gets a confirmation prompt that names its domain.
- Linked text is as untrusted as any opened file: same rendering rules, and remote images still load only as they do for files.
- `noAI` sessions never reach the writing partner or agents. Linked text is never sent anywhere except its own host.

## Upstream work

| Repo | Work |
| --- | --- |
| Pixerate/editor (PixerateCore), Pixerate/editor#1085 | The loopback server (`MCPHTTPServer`) handles one request per connection and has no WebSocket, streaming, extra routes or per-route Origin policy. Add WebSocket upgrade (RFC 6455) on `NWListener`, long-lived connections, routes with their own Origin and auth policy, and an `[::1]` listener. A pairing-token store and settings UI belong beside `MCPServerController`/`MCPServerSettingsView`. This also gives the agent bridge a channel for `list_changed`, which it cannot send today. |
| Pixerate/editor (text sync), Pixerate/editor#1086 | Make `mapPosition(_:through:assoc:)` public. Add a small, shared `LinkedTextSession` model (revision, `base`, apply-with-selection-mapping, UTF-16 contract) in Swift and TypeScript, with conformance tests in `packages/conformance` so Swash, the extension and web clients behave the same. |
| Pixerate/editor (web editors), Pixerate/editor#1087 | A read-only "editing elsewhere" mode for the Svelte/React editors: a banner with Take Back, remote Markdown applied as a minimal change that keeps the reader's place, and a change callback with Markdown. Any Pixerate web app then gets Edit in Swash almost for free. |
| Pixerate/critical-path, Pixerate/critical-path#193 | Task updates are last-write-wins. Add optimistic concurrency (a version or `If-Match` on update, 409 with the current value) so edits from Swash and from the web cannot overwrite each other silently. |
| Pixerate web apps (first host) | Tracked in the host app's own repo: the Edit in Swash button, provider endpoints or the `swash-link` client, the mirror state in the field, and scoped tokens. |
| Realtime service | Tracked privately: SSE fan-out across server instances, and token auth for native clients, if the provider's `events` stream is built on it. |

## Phases

1. **Prototype (macOS): #440, #441.** `LinkSession` and the linked-document window, GhostText-compatible server (temporary, standalone listener), recovery drafts. Try it daily with the existing GhostText extensions.
2. **Swash Link v1 (macOS): #442.** PixerateCore WebSocket support and pairing, the `/link` protocol, Settings › Other Apps, the Swash browser extension (Chrome and Firefox, Safari bundled in the app) and the `swash-link` JS client. The web editor's "editing elsewhere" mode.
3. **Remote providers (macOS and iOS): #443.** Discovery, grants, `GET`/`PUT`/events/presence, iOS linked-document scene and `applyAgentEdit` equivalent, first host integration, critical-path concurrency.
4. **Extras.** `swash --wait` as `$EDITOR`, a Shortcuts "Edit Text in Swash" action, AppleScript support.

## Open questions

- Should Swash Link share the agent bridge's port, or have its own? Sharing means one listener and one firewall story. Separate means turning Agents off can't affect links. This design proposes sharing the listener with separate switches.
- Where should the extension and `swash-link` client live: in this repo (`extension/`, alongside `site/`) or in their own repo?
- Should Swash keep a linked document's history after the session ends (a "recent linked texts" list), or only the recovery draft?
- How should rich-text-only hosts work (contenteditable without Markdown)? The extension could convert HTML to Markdown with `HTMLToMarkdown` and back, but the round trip is lossy. Proposed: support it read-mostly, and recommend host integration instead.
- Does the App Store review accept a GhostText-compatible server on a fixed port? The entitlements (`network.server`) are already present for the agent bridge.

## Testing

- Unit: protocol encoding and decoding, pairing, revision and `base` handling, UTF-16 edits with emoji and combining marks, reconnect and resume, provider 409 handling.
- Conformance: the shared `LinkedTextSession` fixtures run against both the Swift and TypeScript implementations.
- End-to-end on macOS: a headless WebSocket client opens a session, types on both sides and checks that the texts converge. For GhostText, a scripted client sends its message shape.
- iOS: per AGENTS.md, check linked windows on iPhone, iPad and iPhone Duo, including continuity across opening and closing.
