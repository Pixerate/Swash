# Swash Brand

> Draft for review. Collected from the app icon ([APP_ICON.md](APP_ICON.md), `brand/swash-avatar-1024.png`), the marketing site's colours and headline (`site/src/styles/global.css`, `site/src/components/SwashHeadline.svelte`), the App Store screenshots (`scripts/generate_app_store_screenshots.sh`) and the Swash sticker set's style guide (`Pixerate/stickers`, `docs/sets/swash.md`). A person needs to approve it before it counts as settled.

This page is the reference for drawing Swash's own UI elements: list bullets, task checkboxes, callout icons, empty states, and anything else Swash draws itself instead of using a system control. System controls (toolbars, sheets, menus, Settings) stay standard iOS and macOS and follow the HIG.

## Identity in one line

A calligraphic serif **S** with a looping **swash** flourish that breaks up into small **rounded-square pixels**. The swash stands for writing and the pixels stand for Pixerate.

## One palette, two finishes

Everything uses the same colours: pink → fuchsia → violet → indigo, with violet-black ink, cool white and obsidian. Only the finish changes.

| Where | Finish |
| --- | --- |
| App icon, avatar | Glossy and dimensional: a neon glow on a dark obsidian-violet background. |
| Marketing site, UI chrome | Flat: the site's ink, page and surface colours with the fuchsia accent, and pixel-square speckles in the gradient. |
| Marketing images (App Store screenshots and other promotional images) | Dark and glowing, like the icon: an obsidian page-to-surface gradient with soft pink, fuchsia, violet and indigo glows and a few pixel-square speckles, a display headline with the ribbon curl, a muted subhead, and the real app window with a soft shadow. Made by `scripts/generate_app_store_screenshots.sh` (`.agents/skills/app-store-screenshots`). |
| Stickers (`art/swash/`) | Flat and calm: violet-black ink on cool white by day, lavender on obsidian by night, swashes in the pink → fuchsia → violet gradient, pixel-square speckles, and a soft fuchsia glow by night only. |

The sticker guide's section "Relationship to the Swash brand" says what the stickers share with the app: the palette, the swash stroke, the pixel square, and tintable flourishes taking the Swash accent inside the app.

## Palette for UI elements

| Role | Light | Dark | Notes |
| --- | --- | --- | --- |
| Accent (primary fuchsia) | `#C800DE` | `#EE6BFF` | Use the darker value on light backgrounds so it has enough contrast; it is Pixerate's `--primary`. |
| Accent on tinted pages | `#B400C8` | `#EE6BFF` | The marketing site's `--accent`, and the tint for sticker flourishes inside Swash. `#C800DE` falls just short of 4.5:1 on the site's `#FBF9FC` page; `#B400C8` reaches 5.3:1. |
| Accent gradient | `#EC4899` → `#E12AFB` → `#8E51FF` | same | For small fills only, such as active states (not list markers, which are native). |
| Deep indigo | `#4338CA` | `#6D63F0` | Gradient end and secondary accent. |
| Muted marker | `secondaryLabel` | `secondaryLabel` | Unticked boxes and bullets at rest, so the text stays the focus. |

## Page and text colours

The marketing site's colours (`site/src/styles/global.css`). Marketing images use the dark set.

| Role | Light | Dark |
| --- | --- | --- |
| Page | `#FBF9FC` | `#0D061A` |
| Surface | `#FFFFFF` | `#1A0B2E` |
| Ink | `#1A1024` | `#F4EEFB` |
| Muted text | `#5E5470` | `#A99CBD` |
| Hairline | ink at 10% | white at 10% |

`Assets.xcassets/AccentColor` is still the system default (blue). Setting it to the accent above is a separate decision, because it recolours every system control.

## Shapes

- **Pixel square:** a rounded square whose corner radius is about 28% of its side, the same shape as the pixels in the icon. It is Swash's base shape for small decoration (not list markers, which are native SF Symbols).
- **Swash stroke:** a calligraphic stroke that is thin on one side and thick on the other, with tapered ends. Use it for flourishes, not for outlines or list ticks.
- **Ribbon curl:** the swash stroke as a motion effect, Flair's `swash-text` shader. A glossy ribbon swashes through a headline, under the letters along the baseline and over them in a loop, then frosts away. It runs tail `#FFB38A` → middle `#ED6BFF` → head `#B58CFF` in dark mode (head `#8021FF` in light mode), quiet: a little glow and few sparkles (`site/src/components/SwashHeadline.svelte`). Use it on one headline per page or image, never on body text. In a still image, show the whole curl before it frosts away (progress 0.6, `scripts/app_store_headline/index.html`).
- **Speckles:** tiny round dots or pixel squares. Decoration for art and empty states only, never for inline text markers.

## Type

- **Display headlines** (the site's hero, marketing images): New York, bold, with tight tracking (about −0.025 em), falling back to `ui-serif`.
- **Subheads and body copy** in marketing: the system sans (SF Pro), regular, in the muted colour under a headline.
- **Inside the app**, the system fonts and the editor's own typography settings apply; this section doesn't change them.

## Inline Markdown markers

List markers in the editors look native, not on-brand: they're SF Symbols, like Reminders and the system's lists. Both editors draw them the same way (`StyledLayoutManager` on iOS, `SwashLayoutManager` on the Mac; the shared choices are `ListMarkerStyle` in `EditorSupport.swift`):

- **Task, unticked:** `circle`, a Reminders-style circle, in `secondaryLabel`.
- **Task, ticked:** `checkmark.circle.fill` in the theme accent. Dim the item's text as the editor does today.
- **Bullet, level 1:** `circle.fill`. **Level 2:** `circle`. **Level 3 and deeper:** `square.fill`. All small (the symbol's small scale, at about 0.42× the line's font size, bold so the ring holds up) and in `secondaryLabel`, centred in the checkbox column.
- **Numbered lists:** keep the text numerals, in the system font's monospaced digits, coloured `secondaryLabel`.
- **Size comes from the line's font.** Never use a fixed point size: the symbol configuration takes its point size from the item's font, so markers follow Dynamic Type, the Typography setting and headings. A checkbox is as tall as the text (medium scale, regular weight).
- **Centre markers on the first line:** on the item text's cap height, not on the line fragment, so they don't sit low next to large fonts or wrapped lines. An empty item (`- ` or `- [ ] `, often the last line) has no text to measure, so the body font is centred in its line instead.
- **Accessibility:** markers must meet 3:1 contrast against the editor background in both appearances (they're adjusted when a theme's colours fall short). Under Increase Contrast, use `label` instead of `secondaryLabel`.
- **Respect Focus mode:** markers fade with their paragraph.
- **Tap targets:** on iOS a checkbox's tap target is at least 44×44 pt, centred on the drawn circle; on the Mac a click on the circle or just around it toggles the task.

## Voice

Swash is calm, bookish and precise. Interface text is short and plain. Errors say what happened and what to do next, never just "couldn't complete the request".

Marketing copy (the App Store listing, screenshots, the site) doesn't say "AI": it puts some people off. Say what Swash does instead (fixes spelling, rewrites rough notes) and name features by their own names (Copyedit, Ghostwrite).
