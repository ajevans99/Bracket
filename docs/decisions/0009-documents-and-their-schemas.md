# 0009: Documents and their schemas

## Context

A document is one file to the system, but checking one takes two: the document and its schema. SwiftUI and
the sandbox only know about the first. Bracket 1.0 stored a bookmark to the schema under the document's
path. That lost the schema when the document was renamed or moved. If the schema was deleted, the document
opened without one and didn't say so.

Neither way of finding a file is enough by itself:

| What happened | Path | Bookmark |
|---|---|---|
| Renamed or moved | Lost | Found |
| Replaced by an app that saved it | Found | Found |
| Replaced, then renamed | Lost | Lost, unless it was renewed in between |

An app can read only the files it's given. On a Mac, it can see that a file is beside a document but not
read it. On iPhone and iPad, it can't see it.

## Decision

- Each document has one record: its path, a bookmark, its schema, and what its window showed. A document is
  found by path first. If no record has that path, Bracket looks for a record whose own file is gone and
  whose bookmark leads there. Bookmarks are renewed when files are opened and saved.
- What the window showed is in the record and not in the scene's storage, because on iPhone one scene shows
  many documents.
- A schema comes from the first of these that there is: the one someone attached, the file named in
  `$schema`, then `Name.schema.json` or `Name.jsonschema` beside the document. Detaching is remembered, so
  nothing is attached again.
- A web address in `$schema` is never fetched. It matches a file beside the document only if that has the
  same name and the same `$id`.
- When a schema is in a folder that Bracket can't read, it asks for the folder. That covers every document
  in it, and Settings lists the folders.
- Bracket keeps a copy of each document's schema, up to 1 MB. If the file goes missing, it says so and
  validates with the copy, which can't be edited. When the file is back, it's used again.
- A file that isn't a schema is refused. JSON Schema ignores keys it doesn't define, so without this
  every document would match a package.json.

Considered and not chosen:

- **A project file or package** that holds both. Bracket opens files that other tools own, and those need to
  stay where they are.
- **Writing `$schema` into the document.** That changes someone's file, and some formats don't allow it.

## Consequences

- Bracket keeps the last 300 documents' records. Those with a draft are kept however old they are.
- On iPhone and iPad, a schema beside a document outside of Bracket's folder is found only after the folder
  is allowed. Find Schema in Folder…, in the Schema menu, asks for it.
- A copy of a document made in Finder or Files is a new document. It can find its schema by itself, but doesn't take over one that
  was attached.
- Schemas deleted by a tool that doesn't coordinate with other apps, such as `rm`, are noticed when Bracket
  next becomes active.
