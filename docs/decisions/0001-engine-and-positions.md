# 0001: Engine and positions

## Context

Selecting the value behind a problem, following the insertion point, and editing one value without
disturbing the rest all need to know where each value is in the text. swift-json-schema's
`JSONValue` has no positions, and a tree of enums is too big for a file with millions of values.

## Decision

`BracketCore` has its own parser. It reads UTF-8 and produces `JSONTree`: one 32-byte record per
value, in document order, with the value's range, kind, depth, and parent. Strings and numbers stay
in the text until something needs them.

- A value's index is its place in the document. Its descendants follow it, so skipping, collapsing,
  or searching a subtree is a scan over a range.
- Edits are text edits. Changing a value replaces its range, which leaves every other byte as it was.
- `JSONValue` is built only to validate.

## Consequences

- There are two parsers to keep in agreement. A test gives both 60,000 generated documents and
  checks that they accept the same ones and read the same values.
- A repeated key is kept and reported as a warning. `JSONValue` keeps the last, so that's the one
  validated.
- Any edit parses the whole document again. At about 600 MB per second that's cheaper than the
  bookkeeping it would take to avoid.
