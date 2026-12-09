# App Store listing (Mac, first release)

> **Draft, written by AI. A person must review it before it's submitted.** This is what gets written to App Store Connect (app `6844467484`, primary locale en-GB, plus en-US) through the API. Change it here first, then re-apply it.

## App information

| Field | Value |
| --- | --- |
| Name (30) | Swash: Markdown Writing App |
| Subtitle (30) | Tidies up as you type |
| Primary category | Productivity |
| Secondary category | Developer Tools |
| Privacy policy URL | https://pixerate.com/privacy |
| Content rights | Contains no third-party content |
| Age rating | 4+ (every questionnaire answer "None" / "No") |

## Version 1.72.0 (first release; App Store Connect's version record was renamed from 1.0)

| Field | Value |
| --- | --- |
| Support URL | https://pixerate.com/support |
| Marketing URL | https://swash.pixerate.com |
| Copyright | 2026 Pixerate Limited |

### Promotional text (170)

Just write. Swash dots the i’s and crosses the t’s: a writing partner follows a few words behind you, fixing spelling, capitals, punctuation and formatting as you go.

### Keywords (100)

editor,notes,grammar,spelling,proofread,autocorrect,punctuation,copyedit,ghostwriter,latex,math

### Description

Just write. Swash dots the i’s and crosses the t’s.

Swash is a native Markdown editor for the Mac with a writing partner that follows a few words behind you. It quietly fixes spelling, capitals, punctuation and formatting, so you stay in the sentence you’re writing while it takes care of the ones you’ve finished.

COPYEDIT, ON FROM THE START
• Spelling: typos are put right as you move on to the next word.
• Capitals: sentences start with a capital, and a lone i stands up straight.
• Apostrophes: contractions get theirs, and “its” only becomes “it’s” where it should.
• Full stops: finish a paragraph and the full stop or question mark is already there.
• Formatting: lists renumbered, and headings, spacing and tables tidied once you move on, without changing what you wrote.
• Typography: curly quotes, proper dashes and ellipses, in prose only.

Copyedit runs on your Mac. You watch Swash’s own cursor make each fix, every fix is its own undo step, Swash learns which ones you undo, and it never touches code, maths, links or tables. When it isn’t sure, it underlines instead of changing anything.

GHOSTWRITE, WITH SWASH PRO
Type rough notes and pause. Ghostwrite rewrites them in place into finished sentences, and one undo puts your version back. Swash Pro also suggests grammar fixes (agreement, tense and missing words) when you pause, and tidies up Quick Notes. Without Pro, grammar suggestions come from Apple Intelligence on Macs that support it.

WRITE MARKDOWN THE WAY IT LOOKS
• Headings, lists, tables and to-dos appear formatted as you type, while the file underneath stays plain Markdown that opens anywhere. Switch to Source whenever you want to see the marks.
• Type / on an empty line to insert a heading, callout, code block, divider or table.
• Paste from web pages, Google Docs, Word or Pages and get clean Markdown.
• Mermaid diagrams and KaTeX maths render in place, even offline. Tables are editable cell by cell, code is highlighted, and GitHub alerts and footnotes just work.

NOTHING ON SCREEN BUT THE SENTENCE
Focus Mode dims everything except the paragraph or sentence you’re in. Add Typewriter Scrolling to keep your line in the middle, or go distraction-free and lose the window chrome too.

A PROPER MAC APP
• Quick Note: press ⌃⌥⌘N in any app to jot something down.
• Import Word, RTF, HTML and OpenDocument files; export to PDF or HTML, print, or copy as rich text.
• Formatted Quick Look previews and thumbnails in Finder.
• Light and Dark Mode, autosave and version history, iCloud Drive, VoiceOver, Services, AppleScript and Shortcuts.
• Built for agents too: an agent can read and edit the document you’re looking at through the Model Context Protocol.

SWASH PRO
Copyedit and everything above are free. Swash Pro adds Ghostwrite, grammar suggestions and Quick Note tidy-up. Ghostwrite sends only the paragraph you’re writing and a little context to Pixerate, never the whole document, and Pixerate doesn’t keep your text.

Swash Pro is a monthly or yearly auto-renewing subscription, and can be shared with your family through Family Sharing. Payment is charged to your Apple Account, and the subscription renews unless you turn it off at least 24 hours before the end of the period. Manage it in your App Store account settings.

Terms of Use: https://www.apple.com/legal/internet-services/itunes/dev/stdeula/
Privacy Policy: https://pixerate.com/privacy

PRIVATE BY DESIGN
No tracking and no account needed. Your files stay where you put them.

## en-US localisation

Added on 2026-12-08 so the US store reads in American English. Same as en-GB except:

| Field | en-US |
| --- | --- |
| Promotional text | "…fixing spelling, capitalization, punctuation and formatting." ("as you go" dropped to stay within 170) |
| Description | "capitalization" for "capitals" (intro and the Capitals bullet), a "Periods" bullet for "Full stops" ("the period or question mark"), and "math" for "maths" (twice) |
| Name, subtitle, keywords, URLs | Same as en-GB |
| Screenshots | `LOCALE=en-US scripts/generate_app_store_screenshots.sh`: "Diagrams, math and tables", and US copies of the sample documents (dollars, "period", a Seattle trip) in `scripts/app_store_samples/en-US/` |
| Subscription group and plans | Same names and descriptions as en-GB |

## Screenshots

Four Mac screenshots per localisation, made with `scripts/generate_app_store_screenshots.sh` (see `.agents/skills/app-store-screenshots`) and uploaded to each version localisation's `APP_DESKTOP` set.

1. Tidies up as you type / Spelling, grammar, punctuation and formatting, fixed as you write.
2. Diagrams, maths and tables (en-US: math) / Mermaid and LaTeX render in place, even offline.
3. Nothing on screen but the sentence / Focus Mode dims everything but what you're writing.
4. Plain Markdown, the way it looks / Formatted as you type, with plain .md files underneath.

## Naming options considered

No "AI" in the name or subtitle: it puts some people off.

| Name (30) | Subtitle (30) | Why |
| --- | --- | --- |
| **Swash: Markdown Writing App** | **Tidies up as you type** | Chosen. Same shape as "Ulysses: Writing App"; "Markdown" and "writing" in the name, where Apple weights words most. |
| Swash: Markdown Editor | Tidies up as you type | "Markdown editor" is the category's most common phrase, but it says less about writing. |
| Swash: Markdown & AI Writing | Grammar, spelling & rewriting | Dropped: uses "AI". |

## Review notes

No account is needed to use Swash or to buy Swash Pro; signing in to a Pixerate account (Settings › Account) is optional. To try Swash Pro, buy it in Settings › Account with a Sandbox account: it unlocks Ghostwrite (set the writing partner to Ghostwrite in Settings › Writing, type a rough sentence and pause) and Quick Note tidy-up. Accounts can be deleted at https://pixerate.com/settings/account/delete.

Contact name, email and phone: entered by hand in App Store Connect, not kept here.

## Swash Pro subscription group

Created through the API on 2026-12-08: group `22678127`, monthly `6844468439`, yearly `6844468652`.

| Field | Value |
| --- | --- |
| Group reference name | Swash Pro |
| Group display name (en-GB, en-US) | Swash Pro |
| Monthly | `com.pixerate.swash.pro.monthly`, reference name "Swash Pro Monthly", 1 month, level 1 |
| Yearly | `com.pixerate.swash.pro.yearly`, reference name "Swash Pro Yearly", 1 year, level 1 |
| Monthly display name / description | Swash Pro Monthly / Ghostwrite and Quick Note tidy-up, monthly |
| Yearly display name / description | Swash Pro Yearly / Ghostwrite and Quick Note tidy-up, yearly |
| Availability | All territories |
| Family Sharing | On for both plans (it can't be turned off again), matching `Swash.storekit`. |
| Prices | US $3.99 monthly, $29.99 yearly; every other country uses Apple's equalised price for those (for example £3.99 / £29.99, €3.99 / €34.99). |
| Review screenshot | Settings › Account with both plans and prices on a 2880×1800 canvas, from `ONLY=subscription scripts/generate_app_store_screenshots.sh`. Uploaded 2026-12-08; both plans Ready to Submit. |
