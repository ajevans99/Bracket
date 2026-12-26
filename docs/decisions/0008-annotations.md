# 0008: Ask the validator which choices apply

## Context

A schema says more about a value than whether it's valid: what it's for, that it's deprecated, what its
default is. JSON Schema calls these annotations. Bracket read them from the schema by following a value's
path, which can't tell which member of a `oneOf` the value fits. The inspector showed the first member's
description, and defaults and deprecated keys inside choices were left out.

swift-json-schema returns annotations for what applied, but a schema with none, such as
`{ "type": "string" }`, leaves no trace.

## Decision

- Before validating, each choice gets a marker: a keyword JSON Schema doesn't define, whose value is the
  choice's place in the schema. The validator returns those as annotations, so every choice that fits
  leaves a trace. An `if` without an `else` gets one that's only a marker, to know when `then` doesn't apply.
- Bracket still reads what a schema says from the schema itself, and uses the markers to follow the right
  choices. That keeps one way of looking things up, with or without validating.
- Where nothing is known, because a value breaks a rule or hasn't been validated, every choice might
  apply, as before.
- Keywords that JSON Schema doesn't define are shown as they are.
- Content inside text is decoded and checked with its `contentSchema`. Draft 2020-12 says that isn't part
  of validating, so problems with it are warnings and don't make a document invalid.
- A `contentSchema` can refer to the rest of its schema. It's validated through a small schema that holds
  the whole one and refers to the part.

## Consequences

- Validating with a schema that has choices takes longer: 0.6 seconds instead of 0.4 for 5 MB in one
  test. Other schemas aren't affected.
- In a document over 200 KB, defaults and deprecated keys inside choices appear once it's been validated.
- An array item that breaks a rule loses its markers, and so do the values in it.
- Validate JSON in Shortcuts lists the validator's own annotations. It doesn't check content inside text.
