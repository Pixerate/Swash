---
name: swash-build-test
description: >-
  Build Swash, compile application extensions, and execute the GFM spec compliance tests.
  Use when compiling the macOS project, running tests, or validating changes before committing.
---

# Swash Build & Test Workflow

This skill guides building the Swash macOS application, its app extensions, and running test suites.

## 1. Quick Build Verification

To quickly verify that the application compiles without code signing requirements:

```bash
xcodebuild -scheme Swash -configuration Debug build CODE_SIGN_IDENTITY="-"
```

The `Swash` target is multiplatform (macOS, iOS, iPadOS). Build both platforms:
```bash
xcodebuild -scheme Swash -destination 'generic/platform=macOS' -configuration Debug build CODE_SIGN_IDENTITY="-"
xcodebuild -scheme Swash -destination 'generic/platform=iOS Simulator' -configuration Debug build CODE_SIGNING_ALLOWED=NO
```
To run on a simulator, boot one (`xcrun simctl boot "iPhone 17"`), then install `build/.../Debug-iphonesimulator/Swash.app` with `xcrun simctl install booted <path>`. Sample documents can be copied into `$(xcrun simctl get_app_container booted com.pixerate.Swash data)/Documents`, where the document browser lists them under On My iPhone › Swash.

Check iOS changes on an iPhone, an iPad and an iPhone Duo (AGENTS.md). The Duo needs its own simulator runtime (iOS 27.1 or later; the iPhone Duo build is listed as `com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4`). If `xcrun simctl create "iPhone Duo" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo` says no runtime is available, download one with `xcodebuild -downloadPlatform iOS` (about 8.3 GB; free the space first). Then:
- Fold and unfold with the iOS Simulator tool's `set_posture` (`closed`, `open`, `half_open` with an `angle`), and `posture` reports which screen is lit. Taps use the lit screen's points: about 466×678 closed and 951×669 open.
- Closed, the toolbar is a vertical bar on the trailing edge; with the keyboard up it holds only Back and the overflow menu. Open is regular width: the outline split view, with Share in the title menu.
- `SizeClassContinuityTests` and the iPhone 18 Pro Max (which changes size class when rotated) cover most fold behaviour without the Duo; the fold position, the Flair fold transition and the vertical bars still need the Duo.
- A blank document screen at about 75% CPU is an update loop, not a slow start: check `top -pid` and `sample` (GOTCHAS #116). Focus Mode also hides the bar, so check `focusMode` in the app's preferences plist before calling a screen broken.
- On a freshly booted simulator, Create Document can spin for 5–25 s and Browse can show "Folder is Empty" because of the system document browser, not Swash (GOTCHAS #127).

The iOS build also compiles the `SwashStickers` iMessage extension, but embeds it only when `Packages/PixerateStickers` is the real Pixerate/stickers package; with the committed open-source stub, `Swash.app/PlugIns` must not contain `SwashStickers.appex` (GOTCHAS #73).

To compile specific app extensions (macOS only):
```bash
# Quick Look Extension
xcodebuild -scheme SwashQuickLookExtension -configuration Debug build CODE_SIGN_IDENTITY="-"

# Share Extension
xcodebuild -scheme SwashShareExtension -configuration Debug build CODE_SIGN_IDENTITY="-"

# Widget Extension
xcodebuild -scheme SwashWidgetExtension -configuration Debug build CODE_SIGN_IDENTITY="-"

# Thumbnail Extension
xcodebuild -scheme SwashThumbnailExtension -configuration Debug build CODE_SIGN_IDENTITY="-"
```

## 2. Running GFM Spec Tests

Swash validates its markdown parsing against the GitHub Flavored Markdown (GFM) spec and snapshot suite:

```bash
./scripts/run_spec_tests.sh
```

This compiles `Tests/GFMSpec/GFMSpecRunner.swift` with the Swash markdown components and executes the test suite. Ensure all tests pass with zero failures.

## 3. Markdown Conformance (shared editing corpus)

Swash's editing engine (`PixerateMarkdown`, from the Pixerate editor repo) is held to the shared corpus in `@pixerate/markdown-conformance`. Both come from the editor repo at the revision `Package.resolved` pins; `scripts/pixerate_markdown.sh` fetches them into `build/pixerate-editor` (set `PIXERATE_EDITOR_DIR` to use a local checkout instead):

```bash
./scripts/run_conformance_tests.sh            # all cases
./scripts/run_conformance_tests.sh --verbose  # print every case
./scripts/run_conformance_tests.sh --case link-update-url
```

This builds the `PixerateMarkdown` module and compiles `Tests/MarkdownConformance/ConformanceRunner.swift` against it (Foundation only, no app target). Each fixture's selection markers (`‸`, `⟦…⟧`) become a raw-Markdown UTF-16 range; `format.*` commands go through `FormatCommandEdits` and `edit.*` through `MarkdownEditingCommands`. Cases with `skip.swash` upstream, or in the runner's `localSkips`, are reported as skipped with their reason. It exits non-zero on any failure, and the PR build runs it.

The Format menu, shortcuts, bubble-menu labels and code languages come from the manifest, generated into the engine in the editor repo (`scripts/gen-swift-markdown.mjs`). To take a new manifest or engine, bump the PixerateMarkdown dependency, then fix (or locally skip, with a reason) any new conformance failures. See GOTCHAS #45, #46 and #63.

To take a new Flair release (`Pixerate/flair`, the `FlairEffects` package), bump its package reference and `Package.resolved`, then run `WritingPartnerStyleTests` (in the iOS test target) and look at Settings › Writing › Partner style on the Mac and in the simulator (iPhone, iPad, iPhone Duo). Every text treatment the release offers must be listed there with a live preview, and ribbon curl must stay the default: the picker reads Flair's catalogue (`FlairTextTreatments.all`) at run time, so new treatments need no Swash change, and a style the release drops falls back to ribbon curl. Never list styles by hand. See GOTCHAS #179.

## 4. Other Test Suites

```bash
./scripts/run_commonmark_spec.sh   # CommonMark/GFM parser spec and engine checks (PixerateMarkdown)
./Tests/EditorAudit/run_audit.sh   # render, interaction, bubble-menu and perf harnesses
./scripts/run_rich_render_tests.sh # math and Mermaid rendering
./scripts/run_export_tests.sh      # HTML and PDF export
./scripts/run_paste_tests.sh       # the engine's Confluence/Jira image paste conversion that Swash relies on
./scripts/run_slack_tests.sh       # Slack mrkdwn parsing (Edit Text) and formatting with Slack delimiters
./scripts/run_agent_tools_tests.sh # agent tools (#49) called through a PixerateCore ToolRegistry
./scripts/run_account_tests.sh     # Pixerate account (#60): sign-in and the request gate, against a fake server
./scripts/run_writing_partner_tests.sh # writing partner (#61): the Punctuate voice's fixes as text is typed
./scripts/run_writing_partner_eval.sh  # writing partner (#106): strip-and-restore corpus eval against baseline.json
xcodebuild test -scheme Swash -destination "platform=iOS Simulator,name=iPhone 17" CODE_SIGNING_ALLOWED=NO  # iOS Edit Text editor (Tests/SwashiOSTests)
```

To try the agent tools end to end, launch a Debug build with the embedded MCP server on a spare port: `open -n -a "$PWD/build/.../Swash.app" "$PWD/doc.md" --args -agentBridgeEnabled YES -agentBridgePort 4478 -ApplePersistenceIgnoreState YES` (`open -a` needs an absolute path, and the listener can take up to a minute on first launch). Then POST JSON-RPC to `http://127.0.0.1:4478/mcp` with `Content-Type: application/json` (`initialize`, `tools/list`, `tools/call`). Launch arguments override the settings without saving them. See GOTCHAS #69.

After `./scripts/run_spec_tests.sh`, restore the snapshots (GOTCHAS #8).

## 5. Known Build Gotchas

- **Sandbox Permissions**: If `xcodebuild` fails with `Operation not permitted (error code 1 / 257)` when accessing derived data (`~/Library/Developer/Xcode/DerivedData`) or clang module caches (`/var/folders/.../C/clang/ModuleCache`), ensure the command runs with appropriate developer permissions (`BypassSandbox: true` where needed).
- **Derived Data Clean**: If experiencing corrupted Swift module caches or stale build products:
  ```bash
  rm -rf build/DerivedData build/spec-runner
  ```
