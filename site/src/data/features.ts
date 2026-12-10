// The page's claims, in one place. `status: 'soon'` shows a "Coming soon" tag; change it to
// 'shipped' when the issue lands and the tag goes.

export type Status = 'shipped' | 'soon';

export interface Feature {
  title: string;
  body: string;
  /** What the partner does, as before → after. */
  example?: [before: string, after: string];
  status: Status;
  /** The GitHub issue tracking a feature that hasn't shipped. */
  issue?: number;
}

export const REPO = 'https://github.com/Pixerate/Swash';
export const DOWNLOAD = `${REPO}/releases/latest/download/Swash-macOS.dmg`;
/** Swash Pro's plans and prices, on pixerate.com (opens on the Swash tab). */
export const PRICING = 'https://pixerate.com/pricing?product=swash';
/**
 * The Pixerate account page. Signed out, it asks you to sign in or create an account and then
 * comes back here, so one link covers signing up, signing in and managing your account.
 */
export const ACCOUNT = 'https://pixerate.com/settings/account';
export const SUPPORT = 'https://pixerate.com/support#swash';
export const MIN_MACOS = '15.7';

/** What the writing partner tidies. */
export const partnerFixes: Feature[] = [
  {
    title: 'Spelling',
    body: 'Typos are put right as you move on to the next word.',
    example: ['liek', 'like'],
    status: 'shipped',
  },
  {
    title: 'Capitals',
    body: 'Sentences start with a capital, and a lone i stands up straight.',
    example: ['i think', 'I think'],
    status: 'shipped',
  },
  {
    title: 'Apostrophes',
    body: 'Contractions get theirs. “Its” only becomes “it’s” where it should.',
    example: ['dont', 'don’t'],
    status: 'shipped',
  },
  {
    title: 'Full stops',
    body: 'Finish a paragraph and the full stop or question mark is already there.',
    example: ['the end', 'the end.'],
    status: 'shipped',
  },
  {
    title: 'Grammar',
    body: 'Agreement, tense and missing words, suggested when you pause, using Apple Intelligence on your Mac or Swash Pro.',
    example: ['the results shows', 'the results show'],
    status: 'shipped',
  },
  {
    title: 'Formatting',
    body: 'Lists renumbered, headings, spacing and tables tidied once you move on, without changing what you wrote.',
    example: ['#Heading', '# Heading'],
    status: 'shipped',
  },
  {
    title: 'Typography',
    body: 'Turn on curly quotes for proper quotes, dashes and ellipses, in prose only.',
    example: ['"quoted"', '“quoted”'],
    status: 'shipped',
  },
];

/** How the partner behaves. */
export const partnerPrinciples: { title: string; body: string }[] = [
  {
    title: 'Every fix is its own undo',
    body: 'Press ⌘Z and the fix is gone, and only the fix. Your words stay exactly as you typed them.',
  },
  {
    title: 'It learns from you',
    body: 'Undo a kind of fix and Swash makes it less often. Keep undoing it and that rule stops.',
  },
  {
    title: 'It knows what to leave alone',
    body: 'Code, math, HTML, link addresses, front matter and tables are never touched.',
  },
  {
    title: 'Your writing stays yours',
    body: 'Copyedit runs on your Mac with no account. With Swash Pro, only the paragraph you just wrote is sent when you pause, never code, math or tables, and Pixerate doesn’t keep it.',
  },
];

/** The editor underneath. */
export const editorExtras: string[] = [
  'Formatted and Source views',
  'Open a whole folder, with file search and an outline',
  'Find and replace',
  'A “/” menu for blocks',
  'Editable tables and clickable to-dos',
  'Paste from the web, Docs or Word as clean Markdown',
  'Quick Note from anywhere with ⌃⌥⌘N, or from the menu bar',
  'Export to PDF and HTML, or copy as rich text',
  'Import Word, RTF, HTML and ODT',
  'Apple Intelligence Writing Tools and Translate',
  'Quick Look previews, Shortcuts and Services',
  'CommonMark, GitHub, Slack and original Markdown flavours',
];

/** The tools an agent gets over the Model Context Protocol (Swash/MarkdownAgentTools.swift). */
export const agentTools: string[] = [
  'get_text',
  'find_text',
  'insert_text',
  'replace_text',
  'replace_range',
  'replace_selection',
  'set_selection',
  'format_text',
  'set_block_type',
  'list_genui_blocks',
];

export const platforms: { name: string; detail: string; status: Status; issue?: number }[] = [
  { name: 'Mac', detail: `macOS ${MIN_MACOS} or later. Free and open source.`, status: 'shipped' },
  { name: 'iPhone and iPad', detail: 'The same editor and the same files, wherever you write.', status: 'soon', issue: 39 },
];
