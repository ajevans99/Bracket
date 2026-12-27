# 0014: View JSON in the share sheet

## Context

On an iPhone, JSON turns up in other apps: in a message, an attachment, or what an API returns in Safari. To
read it in Bracket, someone first had to save it as a file or paste it into a new document. An action in the
share sheet can show it right there.

An extension has less to work with than an app. It gets about 120 MB of memory, can't see its app's files, and
can't open its app.

## Decision

- **One action that only looks.** View JSON shows the JSON as a tree, checks it with a schema, and saves
  nothing. To edit it, someone shares it again, from there, with Bracket.
- **It's built from Bracket's own files.** They're in both targets. A `DocumentSession` with a `sharedName` is
  read-only, and the views follow it. `VIEW_JSON` marks the few places where an extension can't do what the
  app does.
- **It offers the schemas that documents use**, the ones with the most keys in common first. It uses one by
  itself only if the JSON names it in `$schema`. A wrong guess would list problems that aren't there.
- **The app and View JSON share an App Group.** What Bracket remembers about documents is there, with the
  drafts, copies, and downloads of their schemas. So is a copy of the settings, saved whenever they change.
  View JSON reads all of this, and changes none of it.
- **It never goes online.** Safari runs `Page.js` in the page it already has, and hands over the text. Schemas
  that Bracket downloaded are used ([0012](0012-schemas-in-several-files.md)), and View JSON doesn't offer to
  download others.
- **The activation rule is a query.** The simpler kind, a dictionary, allows either every file or no JSON
  files. The query looks for a type that Safari gives its pages and Apple doesn't document. If that changes,
  only pages in Safari are affected.
- **It shows up to 5 MB, and checks up to 2 MB** with schemas of up to 1 MB in all their files. Checking takes
  about 20 times a document's size in memory, and 40 times its schema's. With these limits it stays under
  100 MB.

Considered and not chosen:

- **Quick Look**, for previews in Files and Mail. iOS 27 doesn't use other apps' previews for JSON.
- **More actions**, such as Format JSON. Shortcuts has those, and they can be in the share sheet too.
- **The summary and X-ray** ([0013](0013-summary-and-x-ray.md)). They're for getting to know a document and
  filling it in. This is for a quick look, and Bracket is close by.
- **Opening a link that's shared.** View JSON would connect to a site that someone else may have chosen. In
  Safari, the page is already there.
- **A framework for what the two share.** All of it would have to be made public, and nobody using Bracket
  would notice.

## Consequences

- It's offered for any text and any web page, because the system doesn't say what's in them. If it isn't
  JSON, View JSON says so.
- A file added to `Bracket` is built into View JSON too. One that can't be has to be excluded in the project.
- It isn't on the Mac, where a file or the clipboard is as quick to open in Bracket.
- An archive without a signature loses the App Group when it's exported. `Scripts/release/appstore.sh` signs
  each one ad hoc first.
- View JSON may not be able to read a schema's other files if they weren't downloaded. It lists what it
  couldn't check.
