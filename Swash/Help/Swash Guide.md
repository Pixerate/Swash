# Swash Guide

Swash is a Markdown editor for the Mac. You write in formatted text, with headings, lists, tables and images shown as they'll look, while your documents stay plain `.md` files that open anywhere.

> [!TIP]
> This guide is read-only. To keep notes in it, choose **File › Duplicate** (⇧⌘S), then save the copy in a folder of your own.

## Getting started

### Open and create documents

- **File › New** (⌘N) makes a new document, ready to type in.
- **File › Open…** (⌘O) opens Markdown documents. It opens folders too, in a folder window (below).
- **File › Open Recent** lists the documents you've had open, and **File › Reopen Closed Document** (⇧⌘T) brings back the one you just closed.
- **File › Import…** (⇧⌘I) turns Word, RTF, HTML, web archive and OpenDocument files into new Markdown documents.
- To open `.md` files in Swash when you double-click them in Finder, go to **Swash › Settings › General** and click **Make Default** next to Default Markdown editor.

Images in a document show in place when they're in the document's folder. If Swash needs permission to read that folder, it says so above the document: click **Grant Access…**, or choose **File › Grant Folder Access…**.

### Folder windows

Choose a folder in **File › Open…**, or drop a folder on Swash in the Dock, and it opens in a folder window: the folder's notes in a sidebar, and the note you pick beside them.

![A folder window, with the folder's notes in the sidebar and a note beside them](images/folder-window.jpg)

- The sidebar has three parts: **Files** (filter the list by name), **Search** (search the text of every note in the folder) and **Outline** (the headings of the note you're reading).
- **Edit › Find › Search in Folder…** (⇧⌘F) goes straight to Search.
- **File › New File in Folder** (⌥⌘N), or the **+** at the bottom of the sidebar, adds a note.
- Control-click a note for **Rename…**, **Show in Finder** and **Move to Trash…**.
- A link to another note in the folder, written as a relative link or as a `[[wiki link]]`, opens that note in the same window.

## Reading and writing

Swash tells reading and writing apart from what you do, so there's no mode to switch.

- **A document you open is ready for reading.** Nothing is in your way: no caret, no writing aids, and no writing partner.
- **A new document is ready for writing.**
- **Reading becomes writing** when you click in the text, type, paste, or use a command from the Format menu. The document stays in writing until you close it.

The writing aids in the **View** menu only apply while you're writing:

- **Focus Mode** (⇧⌘D) dims everything but the paragraph or sentence you're writing. Choose which in **View › Focus On**.
- **Typewriter Scrolling** (⌃⌘T) keeps the line you're writing in the middle of the window.
- **Distraction-Free Writing** (⌃⇧⌘F) goes full screen with just your text.

### Formatted and Source

Swash shows a document in one of two views. Switch with **View › Formatted** (⌘1) and **View › Source** (⌘2).

- **Formatted** shows the document as it will look, and you can write straight into it: the Markdown symbols are hidden.
- **Source** shows every character of the Markdown.

![A document in the Formatted view, with its outline on the left](images/formatted-and-outline.jpg)

![The same document in the Source view](images/source-view.jpg)

To switch views from the toolbar, Control-click the toolbar, choose **Customize Toolbar…** and drag in the view switch. The toolbar can also hold buttons for formatting, inserting, Focus Mode and more.

### The outline

**View › Show Outline** (⌃⌘S), or the sidebar button at the top left of the window, shows the document's headings in a sidebar. Click a heading to go to it. **Edit › Copy Heading Link** (⌃⌘C) copies a link to the heading of the section you're in.

### More in the View menu

- **Bigger** (⌘+), **Smaller** (⌘−) and **Actual Size** (⌘0) change the text size. Settings › Appearance has more.
- **View › Statistic** chooses what the bar at the bottom of the window counts: words, characters, characters without spaces, paragraphs or reading time.

## Find

Press ⌘F, or click the magnifying glass in the toolbar, to search the document.

On macOS 26 and later, a search field opens in the toolbar. Swash highlights every match, and the field shows how many there are. Use the arrows, or ⌘G and ⇧⌘G, to go from one match to the next.

![The search field in the toolbar, with three matches highlighted](images/find-in-toolbar.jpg)

On macOS 15 Sequoia, Find opens the find bar at the top of the document instead.

The find bar also has Replace. While you're writing, choose **Edit › Find › Find and Replace…** (⌥⌘F), or **Find and Replace…** in the search field's menu.

![The find bar, with Replace, at the top of the document](images/find-bar.jpg)

- **Find Next** (⌘G) and **Find Previous** (⇧⌘G) work in both.
- **Use Selection for Find** searches for the text you've selected.
- In the Formatted view, matches inside tables and images can't be highlighted. Swash tells you about them and offers to show them in the Source view.
- In a folder window, **Search in Folder…** (⇧⌘F) searches every note in the folder.

## The writing partner

The writing partner follows a few words behind you while you write and tidies up what you've written. Choose how much it does in **Edit › Writing Partner**, or in **Swash › Settings › Writing**:

- **Off** (⌃⌥⌘0).
- **Copyedit** (⌃⌥⌘1) fixes spelling, capitals, punctuation and formatting as you go. It needs Apple Intelligence (turn it on in System Settings) or Swash Pro. With Apple Intelligence, it works on your Mac without Swash Pro.
- **Ghostwrite** (⌃⌥⌘2), with Swash Pro, also rewrites and fills out your prose in place when you pause. Without Swash Pro, Swash uses Copyedit instead.

The writing partner only works while you're writing. More in the same menu:

- **Pause Writing Partner** (⌥⌘P) pauses it for the document you're in. Choose **Resume Writing Partner** to start it again.
- When the partner isn't sure of a fix, it underlines the text instead of changing it. **Review What to Check** (⌥⌘'), **Next to Check** (⌥⌘]) and **Previous to Check** (⌥⌘[) take you through them, and **Show Other Choice** (⌥⇧⌘') shows another way to fix one.
- **Accept Suggestion** (⌥Return) and **Dismiss Suggestion** answer the suggestion in front of you.
- **Writing Partner Edits…** (⌥⇧⌘E) lists what the partner changed in this document, so you can put any of it back.

You can choose how the partner's changes look in **Settings › Writing**.

### Your writing and privacy

- None of your writing is sent unless you have Swash Pro and the writing partner is on.
- Swash then sends only the paragraph you're writing and a little context around it, never the whole document, and never code blocks, math or tables.
- Pixerate doesn't keep your text.

Settings › Account has more, under Writing Partner Privacy.

### Quick Note

Press ⌃⌥⌘N in any app to jot something down. When you're done, click **New Document** (⌘Return) to open it as a new document, or **Add to** (⌥⌘Return) to add it to the end of the last document you were in. Press Esc to close it.

- Change the shortcut in **Settings › General › Quick Note shortcut**.
- Turn on **Show Swash in the menu bar** in the same place for a menu with Quick Note, New Document, Open… and Open Recent.
- With Swash Pro, the writing partner tidies a Quick Note when you pause or save. Turn this off with **Tidy Quick Notes on pause or save** in Settings › Writing.

## Swash Pro

Swash is free to use. Swash Pro adds:

- Ghostwrite: prose rewritten and filled out in place when you pause.
- Paragraph structure and grammar suggestions when you pause.
- Quick Note tidy-up on pause or save.
- Your vocabulary and house style across devices, with a Pixerate account.

In the Mac App Store version, subscribe in **Swash › Settings › Account**, monthly or yearly. That's also where **Restore Purchases** and **Manage Subscription…** are. If you downloaded Swash from its website, click **Get Swash Pro…** there to subscribe on pixerate.com, then sign in to Swash with the same Pixerate account.

## Signing in with Pixerate

A Pixerate account is optional. To sign in, go to **Swash › Settings › Account**, click **Sign In with Pixerate…** and follow the steps to sign in to Pixerate. Swash shows "Waiting for Pixerate…" until you're done. You can create a free account there too.

![Settings › Account, with the Sign In with Pixerate button](images/pixerate-account.png)

Once you're signed in, the same place shows your account and team, and has **Manage Account**, **Delete Account…** and **Sign Out**. Your account, its teams and subscriptions are on [pixerate.com](https://pixerate.com). Deleting the account doesn't cancel App Store subscriptions.

## Keyboard shortcuts

| Shortcut | Does |
| --- | --- |
| ⌘N | New document |
| ⌘O | Open a document or folder |
| ⇧⌘T | Reopen the document you just closed |
| ⌥⌘N | New file in the folder (folder windows) |
| ⇧⌘I | Import a Word, RTF, HTML or OpenDocument file |
| ⌘P | Print |
| ⌘B / ⌘I / ⌘E | Bold / italic / inline code |
| ⇧⌘X | Strikethrough |
| ⌘K | Link |
| ⌥⌘1 / ⌥⌘2 / ⌥⌘3 | Heading 1 / 2 / 3 |
| ⌥⌘0 | Paragraph |
| ⇧⌘8 / ⇧⌘7 / ⇧⌘9 | Bullet list / numbered list / to-do list |
| ⇧⌘. | Quote |
| ⌥⌘C | Code block |
| ⌘1 / ⌘2 | Formatted / Source |
| ⌃⌘S | Show or hide the outline |
| ⌘+ / ⌘− / ⌘0 | Bigger / smaller / actual size |
| ⇧⌘D | Focus Mode |
| ⌃⌘T | Typewriter Scrolling |
| ⌃⇧⌘F | Distraction-Free Writing |
| ⌘F | Find |
| ⌥⌘F | Find and Replace |
| ⌘G / ⇧⌘G | Find next / previous |
| ⇧⌘F | Search in the folder (folder windows) |
| ⌃⌘C | Copy a link to the current heading |
| ⌃⌥⌘0 / ⌃⌥⌘1 / ⌃⌥⌘2 | Writing partner Off / Copyedit / Ghostwrite |
| ⌥⌘P | Pause or resume the writing partner |
| ⌥Return | Accept the writing partner's suggestion |
| ⌥⌘' | Review what the writing partner wants you to check |
| ⌥⌘] / ⌥⌘[ | Next / previous thing to check |
| ⌥⇧⌘E | Writing partner edits |
| ⌃⌥⌘N | Quick Note, from any app |
| ⌘? | This guide |

## Help and support

- **Help › Swash Support…** opens the [Swash support page](https://pixerate.com/support#swash), with answers to common questions. **Swash Support…** in Settings › Account opens it too, and both fill in your Support ID if you write to us.
- To ask us something, email [support@pixerate.com](mailto:support@pixerate.com). If Settings › Account shows a **Support ID**, include it: it helps us find your account.
- Swash's website is [swash.pixerate.com](https://swash.pixerate.com), and Pixerate's privacy policy is at [pixerate.com/privacy](https://pixerate.com/privacy).
