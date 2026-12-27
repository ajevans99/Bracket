# 0012: Schemas in several files

## Context

Bracket followed references inside a schema and nowhere else. About one in eight of the schemas on SchemaStore
refers to another file or to the web, and teams often keep shared types in files of their own. Values with
those references couldn't be checked.

Three things made this hard. Everything in Bracket, from the outline to suggestions, expects a schema to be
one tree. An app in the sandbox can't read the files beside one it was given. And Bracket promised never to
go online, which rules out schemas that are only there.

## Decision

- **All the files are one tree.** `SchemaDocument` puts them one after another, the first of them first. Its
  values and places stay the same as in its own file, so its editor needs no translating. The outline,
  suggestions, fixes, and notes follow references across files without knowing about files.
- **swift-json-schema gets the files as they are**, by address. Its errors say which one a rule is in.
- **`SchemaCollector` finds the files, and `SchemaLocator` works out where they could be.** Neither reads
  anything itself, so they're tested without a disk. An address is looked for in this order:
  1. Where it says, for a file.
  2. As near on disk as it is to the `$id` of the schema that refers to it.
  3. Beside the schema, or anywhere under its folder, if the file's `$id` is that address.
  4. Among the downloads.
- **What's missing has a reason**: it isn't there, it needs permission, it's on the web, or it isn't a schema.
  Values that depend on it are warnings, because nothing is known to be wrong with them.
- **Another file opens in the schema's place**, with the same editor. `AttachedSchema` does the saving and
  settles conflicts, as it does for the main one ([0006](0006-editing-schemas.md)).
- **Bracket goes online only when someone chooses Download**, which names the site. It also gets the other
  files that the schema needs from that site. Others need their own click. It uses HTTPS without cookies,
  follows a redirect only within the site, and takes at most 10 MB and only JSON. Copies are kept until
  they're removed, and nothing is updated by itself.

Considered and not chosen:

- **Joining the files' text**, by putting the others in the `$defs` of the first. `StandardSchema` does that.
  It changes every place in the text, and pointers into the other files.
- **Asking once and then downloading as needed.** Opening a document could then connect to a site that someone
  else chose, which would learn that it was opened.

## Consequences

- A schema can be in 500 files. For one in 300, 6 MB in all, preparing takes about half a second at first, and
  0.02 seconds after a change to one of them.
- A file for another draft than 2020-12 stops the schema from being used, because its keywords could mean
  something else. Bracket names the file.
- Only the main schema has a copy for when it goes missing ([0009](0009-documents-and-their-schemas.md)).
- swift-json-schema 0.16 applies `$vocabulary` to the schema it's in, where the specification says to ignore it.
  Bracket leaves it out until that changes.
