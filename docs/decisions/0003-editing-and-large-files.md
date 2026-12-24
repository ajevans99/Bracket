# 0003: Editing and large files

## Context

A document can be edited as text or as a tree, and undo, saving, and problems must treat it as one
thing. Text views don't scale to every file. They lay out each line completely, and minified JSON is a
single line. On UIKit there's a second problem. With TextKit 2, `UITextView` lays out text far beyond
the screen for each key, and with TextKit 1 it doesn't. These are times for one key in the middle of a
plain text view, on the same Mac:

| | 0.5 MB | 5 MB | 20 MB |
|---|---|---|---|
| `NSTextView`, TextKit 2 | 1.2 ms | 1.2 ms | 1.3 ms |
| `UITextView`, TextKit 2 | 34 ms | 402 ms | |
| `UITextView`, TextKit 1 | 3 ms | 4 ms | |

## Decision

- The text is the document. Tree edits change the text, through the editor when there is one.
- The text view owns the text while it's on screen, because copying it on every keystroke is slow. It
  stays in the window, hidden, while the tree is showing.
- Text is analyzed off the main actor after a short pause in typing. New typing cancels it. Until it's
  done, the tree can't be edited, because its positions are out of date.
- The Mac editor uses TextKit 2, and the others use TextKit 1. Both color only the paragraphs on
  screen: TextKit 2 asks for each one as it's laid out, and on TextKit 1 `EditorStyler` keeps track.
- Above 50 MB on a Mac, 5 MB elsewhere, or 50,000 bytes in a line, text is shown in rows that can't be
  edited. The tree still edits those documents. Lines over 5,000 characters aren't colored, because
  each key colors its line again.
- SwiftUI saves a document when its undo manager records a change. `UITextView` records changes with a
  private undo manager, so `EditHistory` records them with the document's instead. `NSTextView` uses
  the document's.
- Changes that aren't typed go into UIKit's text storage directly. `replace(_:withText:)` applies the
  keyboard's smart punctuation to the text around the change, which turns JSON's quotation marks into
  curly ones.

## Consequences

- With everything on, a key takes 2 to 3 ms on a Mac at any size up to 60 MB, and about 10 ms at 5 MB in
  the iPhone simulator. Long lines are the slowest: 20 to 30 ms at the limits. Devices haven't been
  measured.
- Saving always writes what the editor shows, whether or not it has been analyzed.
- Undo works the same after a change in the tree, the inspector, or the text.
- Changing how text gets into the UIKit editor means going through `EditHistory`. Text that doesn't
  won't be saved.
