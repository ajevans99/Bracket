# 0011: Folding and pinned lines

## Context

In a long document it's hard to tell where you are, and what you want to compare can be far apart. Code
editors fold blocks and keep their first lines at the top. Here that has to work in two text systems
([0003](0003-editing-and-large-files.md)), while the text is being typed and isn't valid JSON, and in files
with hundreds of thousands of lines.

## Decision

- **Only whole lines are hidden**: those after the opening bracket's line and before the closing bracket's.
  What's left still reads as JSON, and the text itself never changes.
- **What can be folded comes from the text**, and not from the tree, so it works in the middle of an edit.
- **Nothing hides from you.** Going to a value, a problem, or a search result opens what it's in. So does
  editing it. The arrow keys pass over a fold.
- **On a Mac, `FoldingContentStorage` skips what's hidden.** TextKit 2 also has a delegate method for that, but
  calls it for every hidden paragraph.
- **On UIKit, hidden characters get no glyphs.** TextKit 1 then puts them all on one line, and a line takes
  longer the more there is on it. So about every 4,000 characters a line break is kept, on a line with no height.
- **The badge is looked up when a line is drawn.** Text systems keep lines that haven't changed, and folding
  doesn't change them.
- **Pinned lines are the keys that lead to what's at the top**, four at most. A bracket on its own says
  nothing, so an array shows which of its items is there instead. While the text isn't valid they come from
  the last tree, up to where the text has changed since.

Considered and not chosen: replacing what's folded with an attachment. Every position would then need
translating between two texts, and saving, undo, and problems all depend on them.

## Consequences

- In release builds, folding, opening, or going to something hidden takes under 0.1 seconds in a 13 MB
  document on a Mac, even with everything collapsed. In a 5 MB one in the iPad simulator, it takes up to 0.7
  seconds. Devices haven't been measured.
- Collapse All folds at most 20,000 places. If there are more, it folds the outer ones.
- Folds aren't saved with the document's record.
- An object on a single line can't be folded.
