# 0002: Validation

## Context

swift-json-schema 0.15 validates correctly and reports the location of each problem as JSON Pointers
into the document and the schema. A few things needed care:

- It takes about 0.4 seconds per megabyte, and a run can't be canceled.
- It's recursive, and a deep document can overflow a normal thread's stack.
- A `$ref` that leads back to itself without reaching a value, such as `{"$ref": "#"}`, recurses until
  the app crashes.
- It reports the first missing required key, and its messages are written for developers.

## Decision

- Validation runs on a thread with a 128 MB stack. A window has one run at a time. If the document
  changes meanwhile, only its newest version is validated next.
- Documents over 5 MB are validated on request.
- `SchemaDocument` looks for references that loop before validating, and refuses the schema with an
  explanation.
- `ProblemTranslator` turns each result into a message about the value, finds its position, lists
  every missing key, and combines failures that have one cause.
- `format` is checked, unless it's turned off in Settings. The specification leaves this open, and
  people expect `"format": "email"` to do something.

## Consequences

- Marks from the last run move along with the text while the next one works.
- Most of the time goes to work inside the package. A faster validator there makes Bracket faster
  without changes here, and the 5 MB limit should be raised when that happens.
- swift-json-schema is pre-1.0, so Bracket accepts only patch updates to 0.15.
