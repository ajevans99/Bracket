# 0004: Schemas and references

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
- The schema attached to a document is remembered on the device, with a bookmark. It isn't written
  into the document. When a document names a schema with `$schema`, Bracket offers to find it but
  doesn't open it.

## Consequences

- Schemas split across files can't be validated completely yet. Reading neighbors would need access to
  their folder.
- Supporting older drafts belongs in swift-json-schema.
