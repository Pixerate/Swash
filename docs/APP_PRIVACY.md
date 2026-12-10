# App Store privacy answers

This is what Swash declares in App Store Connect's **App Privacy** section (app 6844467484). It's published as of 10 December 2026, for the 1.0 Mac App Store release. Apple's questions are at <https://developer.apple.com/app-store/app-privacy-details/>.

**Keep it accurate.** If a change alters what Swash sends off the device, what pixerate.com keeps, or what an identifier is tied to, these answers, `Swash/PrivacyInfo.xcprivacy`, `docs/writing-partner-privacy.md` and the [Pixerate Privacy Policy](https://pixerate.com/privacy) may all need updating. The App Store Connect answers are changed by hand, so flag it to the user. Apple can reject an update, or remove the app, for answers that don't match what the app does.

## How Apple counts data

- **Collected** means it leaves the device and is kept longer than it takes to answer the request. Text that pixerate.com uses to reply and then discards isn't collected.
- **Linked to the user** means it's tied to an account, a device or any stable identifier, even a pseudonymous one. Data only counts as not linked if it carries no identifier and can't be tied back to anyone.
- **Optional** data still has to be declared.

## The answers

**Do you or your third-party partners collect data from this app?** Yes.

| Data type | Linked | Tracking | Purposes | What it is |
|---|---|---|---|---|
| Contact Info › Name | Yes | No | App Functionality | The optional Pixerate account |
| Contact Info › Email Address | Yes | No | App Functionality | The optional Pixerate account |
| Identifiers › User ID | Yes | No | App Functionality | The App Store customer session (`X-Pixerate-App-Store-Customer`) and the Support ID in Settings › Account |
| Purchases › Purchase History | Yes | No | App Functionality | App Store transaction identifiers, kept so Swash Pro and Family Sharing work across devices |
| Usage Data › Product Interaction | Yes | No | App Functionality, Product Personalization | Whether each writing-partner suggestion was kept, edited or undone, so the partner learns a writer's style |

Why each is linked:

- **Name and email** are the account itself.
- **User ID** is the identifier.
- **Purchase History** is stored against the App Store customer or the account.
- **Product Interaction** is kept per writer or team on pixerate.com (`textLeadStates/user:<id>` or `team:<id>`), with no document text in it.

Someone who never signs in still has the App Store customer ID and Support ID, and that pseudonymous ID is what links their purchases and suggestion history.

**Tracking:** No to every tracking question. `NSPrivacyTracking` is `false` and there are no tracking domains.

## Not declared, and why

- **User Content:** the writing partner and Quick Note tidy-up send a paragraph or a short note, which pixerate.com uses to reply and then discards. Code, inline code, maths and tables are replaced with placeholders first, and document names, folders and other files are never sent.
- **Diagnostics:** Swash has no crash reporting or analytics of its own (decided for 1.0 in #407). Apple's App Analytics and Xcode Organizer don't need declaring.
- **Everything else** (location, health, financial info, contacts, browsing and search history, sensitive info, device ID, advertising data, other data): none.

## Changes that would need new answers

- **Pixie in the Mac App Store build** (`INCLUDE_PIXIE`): add **User Content › Other User Content** (linked; App Functionality and Product Personalization). pixerate.com keeps the short notes she writes about how someone likes to work.
- **Crash reporting, MetricKit uploads or usage events** (#407): add the matching **Diagnostics** or **Usage Data** types.
- **pixerate.com keeping document text**, including suggestion text in the feedback state, or an AI provider that retains requests: add **Other User Content**.
- **A new identifier, account field, or third-party SDK** that sends anything off the device.
- **Product Interaction stored without a user or team ID:** it could then be declared as not linked.

## Privacy manifest

`Swash/PrivacyInfo.xcprivacy` declares the same five types under `NSPrivacyCollectedDataTypes`, each linked and not used for tracking, with the same purposes. Change both together.

_Drafted by Claude Code from the app's code, `docs/writing-partner-privacy.md` and pixerate.com's server code. The answers in App Store Connect were reviewed and published by a person._
