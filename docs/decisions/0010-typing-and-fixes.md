# 0010: Typing, suggestions, and fixes

## Context

Writing JSON by hand is mostly punctuation, and a schema already knows which keys and values are allowed.
Text that's being typed is rarely valid JSON, so it has no tree to look things up in. And there are two text
views, AppKit's and UIKit's, which shouldn't each decide what a key does.

## Decision

- **The engine decides, and the editors do as they're told.** `JSONTyping` turns a character and the text
  around it into a `TypedEdit`: what to replace, and what's selected after. It's tested without a window.
- **Where the insertion point is comes from the text before it.** `TypingContext` reads up to that point and
  keeps track of open objects and arrays. Mistakes elsewhere don't matter.
- **Suggestions come from the same lookups the inspector uses.** Choices in a `oneOf` or `anyOf` that the
  object's other values rule out are left out.
- **One likely answer is shown ahead of the insertion point, and several in a list.** On iPhone and iPad they
  go above the keyboard, where they cover nothing.
- **Each kind of fix is a `FixProvider`.** It names the keywords it helps with, and gets the problem, the
  document, and the schema. It returns changes to the text. To add one, write a type and add it to
  `Fixer.providers`. The popover, the inspector, and Undo need no changes. The tests apply each fix they get,
  and check that the JSON is valid and the problem is gone.
- **Mistakes in the JSON itself** carry their fix from the parser, which knows what it expected.
- **Schemas get all of this from JSON Schema's own schema.** It's eight files, which swift-json-schema
  includes. `StandardSchema` puts seven of them in the `$defs` of the first. Each keeps its `$id`, so their
  references still work. Dynamic references go to the outermost schema, which is where validating starts.

Considered and not chosen: suggestions from a language model. The schema has the right answer, at once and
offline.

## Consequences

- Suggestions are read from the whole text for each key, off the main actor. In a document over 2 million
  characters they're off.
- Fixes are only offered while they're for the text as it is.
- A comma is added when the next value is started, not when Return is pressed, so none is left at the end.
- Joining files this way is how schemas split across files could work.
