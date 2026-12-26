# 0007: Color by meaning, and themes as JSON

## Context

At first, text was the system's red and `null` its pink. JSON is mostly text, so a document with nothing
wrong looked like one full of errors, and real problems didn't stand out. Keys, which people scan for
most, had no color.

Color can also say more in Bracket than in most code editors, because it has parsed the document and
often has its schema.

## Decision

- Keys stand out most. In the themes that aren't about warmth, red and orange are only for problems.
  Tests check that, along with each theme's contrast and how well its colors separate with a color
  vision deficiency.
- A theme colors seven parts of JSON, each with a light and a dark color. It's a JSON file with a schema
  that's built into the app, so Bracket's own editor finds mistakes in one.
- The text, tree, inspector, and comparisons read the same `Appearance`.
- Recognized values, such as colors and dates, are drawn beside the text and never added to it. A number
  counts as a date only when its key says it's a time, such as `created_at`.
- What the schema says about each value, such as that it's the default, is worked out once after the
  document is validated, off the main actor.
- The first highlight rule that fits a value decides how it looks. Rules for a schema come before rules
  for all documents, and are kept by the schema's `$id`, or by its file when it has none.
- Styling is done one paragraph at a time as it's laid out, so its cost depends on what's on screen.

## Consequences

- Documents over 5 MB don't show what the schema says about each value.
- A date appears after a line only when there's room for it. On iPhone, look for it in the inspector.
- Links open only when someone asks, in the browser. Bracket itself still never goes online.
- If a schema without an `$id` moves, its rules don't follow it.
