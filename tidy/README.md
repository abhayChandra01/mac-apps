# Tidy

A small, fast file manager for Mac. Native Swift and AppKit, with no web view and no dependencies. Needs macOS 14 or later.

## Install

1. Unzip `Tidy.zip` and drag **Tidy** to Applications. If you have the earlier version, called Folio, move that app to the Trash first. Your settings carry over.
2. Open it. The app isn't notarized by Apple, so macOS blocks the first launch. Go to System Settings > Privacy & Security and choose **Open Anyway**.
3. Optional: give Tidy Full Disk Access in System Settings > Privacy & Security, so macOS stops asking folder by folder and the Trash can be shown.
4. Optional: choose **Tidy > Use Tidy for Folders** to make it the app that opens folders. Choose it again to go back to Finder.

## What it does

| | |
|---|---|
| Tabs and windows | ⌘T, ⌘1 to ⌘9, ⇧⌘T to reopen a closed tab |
| Split view | ⌘\ shows two folders. ⌥⌘M moves the selection across, ⌃⌘C copies it |
| Four looks | List, grid, columns and Size, which lists the biggest files and folders first (⌃⌘1 to ⌃⌘4) |
| Sorting | Name, size, date added, modified, created or kind (⌥⌘1 to ⌥⌘6), with dividers such as Today and Yesterday |
| Command palette | ⌘K jumps to any folder or runs any command by name |
| Search | ⌘F. Also understands `kind:pdf`, `>10mb`, `ext:txt` and `date:week` |
| Shelf | Drag files to the right edge or the bottom right corner and a sidebar slides in to hold them (or press ⌘S). Drag files out one at a time, or select several and take them together. Parked files turn gray in their folder. ⌥⌘S shows and hides it |
| Path | Select something to see its size and its path, starting from a folder you know |
| Undo for files | ⌘Z reverses copies, moves, renames, replacements and Trash |
| Batch rename | ⇧⌘R on several files: replace, number or patterns, with a live preview |
| Duplicates | Finds files with identical contents and preselects the extra copies |
| Folder sizes | ⇧⌘J |
| Recent | Everything changed in the last week, from the sidebar |
| Convert | Right-click for Convert to PDF (⇧⌘P) or another format. Works for pictures, PDFs, text, Markdown, web pages, and for Word, Excel and PowerPoint through Pages, Numbers and Keynote |
| Convert and edit | ⇧⌘E opens the result first. PDFs: reorder, turn, crop, add and delete pages, highlight, add text, sign. Pictures: crop, turn, resize, format and quality. Text: change the words |
| Archives and pictures | Compress, extract, halve, rotate and combine into a PDF from the right-click menu |
| Trackpad and mouse | Swipe sideways with two fingers to go back and forward, pinch to resize grid icons. A mouse's back and forward buttons work too |
| Drag and drop | Files travel as a card, folders open when you hold over them, and a pane lights up when the drop will land in it |

Finder habits carry over: Space for Quick Look, Return to rename, ⌘↑ and ⌘↓ to move between folders, tags, and ⌘⌫ for Trash. Cut and paste with ⌘X and ⌘V moves files.

## How it treats your files

- Copies are written under a hidden temporary name and appear only once complete.
- Replacing a file puts the old one in the Trash. Nothing is overwritten in place.
- Moving to another disk removes the original only after the whole copy succeeded.
- Only **Delete Immediately** and **Empty Trash** are permanent, and both ask first.

## Converting

- The result goes beside the original, which is never changed. ⌘Z removes it.
- On first launch Tidy asks for everything on one screen: Full Disk Access, which covers every folder and disk, and the use of Pages, Numbers and Keynote. Tidy > Access to Files… shows it again. macOS ties the answers to the app's signature, so without a certificate it forgets them after an update.
- Pages, Numbers and Keynote are kept hidden while they convert, unless they were open already. Then their window shows for a moment.
- CSV to Excel is done by Tidy itself. Codes with a leading zero and long ids stay text. Dates stay text too.
- "(text only)" in a menu means the words survive but most of the layout doesn't: PDF to Word, old .doc files, and Word files when Pages isn't installed.
- Words already inside a PDF can't be rewritten. Text and signatures are added on top.
- Converting happens in `TidyConvert`, a small program inside the app that quits after each job, so its memory goes back to macOS.

## Build

```
./build.sh          # build/Tidy.app for Apple silicon and Intel
./build.sh test     # file engine tests
./build.sh driver   # the app plus a scripted walk-through that takes screenshots
```

`Sources/Core` is the file engine and has no interface code. `Sources/Convert` is the converter program. `Sources/App` is the interface.
