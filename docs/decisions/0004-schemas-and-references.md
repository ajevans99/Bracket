# 0004: Schemas and references

> [0012](0012-schemas-in-several-files.md) replaces what this says about references to other documents.

## Context

Many published schemas are written for Draft 7 or earlier, and many refer to schemas on the web.
swift-json-schema supports Draft 2020-12. Some keywords mean different things in different drafts, so
validating anyway would sometimes give wrong answers without a sign that they're wrong.

## Decision

- Bracket validates with Draft 2020-12, and assumes it when `$schema` is missing.
- For another draft, it names the draft and says it can't validate. The outline still works, because
  titles, types, and descriptions read the same.
- It never downloads anything. The Mac app has no network entitlement, so it can't. A reference to
  another document is shown as unresolved.
- The schema attached to a document is remembered on the device. It isn't written into the document.
  [0009](0009-documents-and-their-schemas.md) covers how schemas are found.

## Consequences

- Schemas split across files can't be validated completely yet. Bracket can now read a folder someone
  allows, so this could follow.
- Supporting older drafts belongs in swift-json-schema.
