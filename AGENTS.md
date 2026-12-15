# Repository Rules

## Gotchas & Known Pitfalls
- **Check GOTCHAS.md**: Check `GOTCHAS.md` before starting work and when encountering issues for known pitfalls, issues, and their solutions and workarounds.
- **Maintain GOTCHAS.md**: Maintain and populate `GOTCHAS.md` with any issues and pitfalls encountered, along with their solutions and workarounds.

## App Store Privacy Answers
- **Flag privacy changes**: `docs/APP_PRIVACY.md` records the App Privacy answers published in App Store Connect. If a change alters what leaves the device, what pixerate.com keeps, what an identifier is tied to, or adds an SDK, tell the user that those answers (and `Swash/PrivacyInfo.xcprivacy`, `docs/writing-partner-privacy.md` and the privacy policy) may need updating. App Store Connect is changed by hand.

## Workspace Skills
- **Use Workspace Skills**: Specialized workflows and procedural runbooks are located in `.agents/skills/` (`swash-build-test`, `changeset-management`, `macos-headless-snapshot`, `macos-sandbox-bookmarks`, `app-store-screenshots`). Follow their procedures for building, changesets, snapshots, sandbox handling, and App Store screenshots.

## Build Output and Disk Space
- **One Build Folder per Session**: Pass one `-derivedDataPath` (for example `<scratchpad>/dd`) and reuse it for every build in the session, whatever the configuration or platform. Don't start a new folder per attempt (`dd2`, `dd-rel`, `dd-ios`, `dd-thumb`…): each Swash build is 1.5–4 GB, and parallel sessions have filled the disk this way.
- **Clean Up When You Finish**: Before ending a task, delete your build folder and any large scratch output you no longer need (frames, archives, screenshot sets). Unregister its apps first, or Finder's Quick Look keeps pointing at the deleted extensions (GOTCHAS #202):
  `find <build-folder> -name '*.app' -type d -exec /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u {} \; 2>/dev/null`
  Don't add `-prune`: it skips Sparkle's `Updater.app` inside `Swash.app`, which stays registered. `-10814` errors are apps that were never registered. Unregistering `Swash.app` also removes its extensions.
  Keep a build only while the user is running it, and say where it is.
- **Simulators**: Reuse existing simulator devices rather than creating new ones, and shut down the ones you booted when you finish (`xcrun simctl shutdown <udid>`).

On completion of any work, agents must execute the following workflow:

## 1. Validation & Testing
- **Run Tests**: Execute all relevant unit, integration, and build tests locally (e.g. `xcodebuild -scheme Swash -configuration Debug build`) to validate that changes do not break existing functionality or introduce regressions before committing.
- **Check Every iOS Device Class**: When a change can be seen in the iOS app, check it in the simulator on an iPhone, an iPad and an **iPhone Duo**. On the Duo, check it closed (outer display, compact, with the toolbar as a vertical bar), open (inner display, regular width), half open (book pose), and across opening and closing (caret, scroll position and keyboard should survive). The `swash-build-test` skill covers setting up the Duo simulator. If the document screen is blank, see GOTCHAS #116 before assuming the change broke it.

## 2. Changeset Creation
- **Requirement**: Every pull request, feature, bug fix, or task MUST include a changeset file generated via `npx changeset` (or by creating a markdown file in `.changeset/<unique-name>.md`).
- **Semantic Bump**: Select the appropriate semantic bump (`patch`, `minor`, `major`) and describe the changes clearly.
- **Verification**: Verify pending changesets before committing using `npx changeset status --since=origin/main`.

## 3. Automatic Commits and Pushes
- **Requirement**: Agents must automatically commit and push their changes to the remote GitHub repository as work is completed.
- **Commit Strategy**: Group changes into logical, atomic commits with clear, descriptive commit messages.
- **Frequency**: Commit and push whenever a coherent sub-task or the main task is successfully completed and verified. Do not wait for multiple unrelated tasks to pile up before committing.

## 4. CI Monitoring & Resolution
- **Monitor CI**: After pushing to GitHub, monitor the GitHub Actions / CI process execution (e.g. using `gh run list` / `gh run watch` or checking status).
- **Fix Errors & Warnings**: If the CI process fails or reports any errors or warnings, inspect the logs immediately, resolve the issues, re-validate locally, and push the fix. Repeat until CI builds cleanly without errors or warnings.

## SwiftUI Dynamic Previews
When adding or modifying SwiftUI `View`s, include `#Preview` dynamic previews per [Previews in Xcode](https://developer.apple.com/documentation/swiftui/previews-in-xcode):
- Use `@Previewable` (`@State` / `@Bindable`), `PreviewModifier`, and `#Preview(traits:)` / `#Preview(arguments:)` for state and layout variants (`PreviewProvider`, `.constant(...)`, and macOS `#Preview(arguments:)` without `@available(macOS 27, iOS 26, *)` are caught by `npm run lint` / `.swiftlint.yml`).

## Product Proposal Domains
`.jazz/domains.json` lists Swash's product areas for weekly automated product proposals (read from the default branch). Keep `name` generic and non-confidential (no app names or codenames), and update `paths` whenever files behind a product area move or rename; structural checks (`id`, `name`, existing `paths`/`docs`) run in `npm run lint`.
