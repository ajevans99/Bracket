# 0002: Validation

## Context

swift-json-schema validates correctly and reports the location of each problem as JSON Pointers
into the document and the schema. A few things needed care:

- It takes about 0.1 seconds per megabyte, and a run can't be canceled. Before 0.16 it took 0.4.
- It's recursive, and a deep document can overflow a normal thread's stack.
- A `$ref` that leads back to itself without reaching a value, such as `{"$ref": "#"}`, never ends.
  Since 0.16 that's reported for each value. Before, it crashed the app.
- It reports each missing key by itself, and its messages are written for developers.

## Decision

- Validation runs on a thread with a 128 MB stack. A window has one run at a time. If the document
  changes meanwhile, only its newest version is validated next.
- Documents over 5 MB are validated on request.
- `SchemaDocument` looks for references that loop before validating, and refuses the schema with an
  explanation.
- `ProblemTranslator` turns each result into a message about the value, finds its position, lists
  every missing key in one message, and combines failures that have one cause.
- `format` is checked, unless it's turned off in Settings. The specification leaves this open, and
  people expect `"format": "email"` to do something.

## Consequences

- Marks from the last run move along with the text while the next one works.
- Most of the time goes to work inside the package. Version 0.16 made Bracket three times as fast
  without changes here, so the 5 MB limit can be raised.
- swift-json-schema is pre-1.0, so Bracket accepts only patch updates to 0.16.
- Keys and patterns are compared by their exact characters, as the package does since 0.16, so what
  Bracket shows and what the validator finds agree.
