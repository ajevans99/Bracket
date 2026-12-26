# 0006: Editing schemas in place

## Context

A schema and a document are worked out together: change a rule, see what it does. At first the attached
schema could only be read. Changing it meant opening it as a document of its own and going back and
forth. A draft couldn't be changed at all until it was saved, and was lost when its document closed.

Editing it beside the document means writing to a second file, which SwiftUI's document system doesn't
know about. It may be open in another window or app.

## Decision

- `AttachedSchema` owns the schema's text, editor, and undo manager. With the document's undo manager,
  a change to the schema would mark the document as changed.
- The document is validated again after a short pause in typing. While the schema isn't valid JSON, it's
  validated with the schema as it last was.
- Text is saved a second after typing stops, and when the document closes, Bracket leaves the
  foreground, or it quits. As in a document, what's saved doesn't have to be valid.
- `FileSync` compares three texts: the one last read or saved, the one being edited, and the one in the
  file. If only the file changed, it's read again. If both did, nothing is written until someone chooses.
  The file is read again inside the coordinated write, so a change that hasn't been reported yet isn't
  overwritten.
- A draft is kept in Application Support with its document. Bracket asks before discarding one that
  someone changed.

## Consequences

- On a Mac, a bookmark made by an earlier version only allows reading. Bracket says so, and attaching the
  file again fixes it.
- Edits that can't be written when a document closes, because of a conflict or an error, are kept as a
  draft for that document.
- The sandbox gives the Mac app access to the schema's file and not its folder, so the file is written in
  place rather than replaced.
