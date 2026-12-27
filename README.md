# Bracket

A native JSON and JSON Schema app for Mac, iPhone, iPad, and Apple Vision Pro. Open source under the
[MIT License](LICENSE).

Bracket opens JSON files of any size as text or as a tree, edits and saves them, and checks them
against a JSON Schema as you type. It's built with SwiftUI's 2027 document API and
[swift-json-schema](https://github.com/ajevans99/swift-json-schema). It's a companion to
[Tablet](https://github.com/ajevans99/Tablet), a SQLite browser. [docs/decisions](docs/decisions/README.md)
explains how it works and why.

## Install

Bracket requires macOS 27 on a Mac with Apple silicon.

- **Homebrew:** Run `brew install --cask ajevans99/tap/bracket`. To update, run
  `brew upgrade --cask bracket`.
- **Download** `Bracket-<version>.zip` from [Releases](https://github.com/ajevans99/Bracket/releases),
  open it, and drag Bracket to Applications.

Bracket for iPhone, iPad, and Apple Vision Pro isn't in the App Store yet. To try it,
[build it from source](#build-run-and-test).

## Documents

- **Text and tree.** Choose View > Text (⌘1) or View > Tree (⌘2). Both edit the same document, and
  the value you select in one stays selected in the other.
- **Summary.** Choose View > Summary (⌘3) to see every item at once, with the items of each array laid on
  top of each other. Each key has one row. What its values have in common is sharp, and what differs is
  a blur. Numbers and dates show how they're spread out. Select a row to count its values in the
  inspector, and click a count to see those items in the tree.
- **Unusual values** are listed in the sidebar once you've opened the summary, such as a price that's text
  when the others are numbers, or a status with a letter wrong. They aren't problems, only worth a look.
- **Open** a file or drag one in. To start from JSON you've copied, paste it into a new document or,
  on a Mac, choose File > New from Clipboard (⌥⌘N). Bracket saves files in the encoding they came
  in, and leaves the layout of what you don't edit alone.
- **View JSON from other apps.** On iPhone, iPad, and Apple Vision Pro, tap Share and choose View JSON to
  see a file, text, or the page in Safari as a tree. You can check it with a schema that your documents use,
  or one in Files. If the JSON names one of yours in `$schema`, it's checked right away. Nothing is saved. To
  edit it, tap Share there and choose Bracket.
- **Edit in the tree.** Select a value and change its key, type, or value in the inspector (⌃⌘I).
  Control-click a row to add, duplicate, or delete. Numbers keep the digits you typed, however many
  there are.
- **Format** (⌃⇧I), **Minify** (⌃⇧M), and **Sort Keys** (⌃⇧S) are in the JSON menu. Undo reverts each
  in one step.
- **Jump To** (⌘K) finds a key anywhere in the document, or goes to a path such as
  `items[2].price`.
- **Copy Path** (⇧⌘C) copies where a value is, as `customer.email`. **Copy JSON Pointer** (⌥⌘C) copies
  the same place as `/customer/email`.
- **Pick up where you left off.** A document opens the way you left it: as text, a tree, or a summary, at
  the same value, with the inspector if it was showing.
- **Compare** a document with another file in File > Compare With…. Bracket lists the values that
  were added, removed, or changed, and ignores layout and the order of keys.
- **Typing.** Brackets and quotes close themselves, wrap what's selected, and a value on a new line gets the
  comma it needs before it. You can turn this off in Settings.
- **Fold an object or array** with the arrow beside its line, or with View > Collapse (⌥⌘[). Bracket shows how
  many keys or items are hidden. Click that, or choose View > Expand (⌥⌘]), to open it.
- **See where you are.** As you scroll, the keys you're inside stay at the top, and arrays show which item you've
  reached, such as "40 of 120". Click one to go to it. You can turn this off in Settings > Colors.
- **Mistakes in the JSON** are marked where they are, with what's expected there and often a fix. Bracket also warns
  about a key that's repeated in the same object, because most software keeps only the last one.

## JSON Schema

- **Attach a schema** in the sidebar or with JSON > Attach Schema…. Bracket remembers it for next
  time, and checks the document again when the schema's file changes. You can rename or move either
  file.
- **Schemas attach themselves** when a document names a file in `$schema`, or when one with its name is
  beside it, such as `Order.schema.json` for `Order.json`. Bracket asks before it reads a folder. You can
  see the folders you've allowed in Settings > Folders. A schema you attach yourself is used instead, and
  one you detach stays detached.
- **If a schema goes missing**, Bracket says so and checks with a copy it saved. Select the schema in the
  sidebar to locate the file or save the copy.
- **Problems** are marked in the text and the tree, and listed in the sidebar. Click one to select
  the value. The inspector shows the rule it broke, and Show Rule in Schema opens the schema there.
- **See what's wrong in place, and fix it.** Rest the pointer on a marked value, or on the dot beside its
  line. On iPhone and iPad, tap it. Bracket offers what would fix it, such as the allowed value you meant or
  the keys that are missing. The inspector has the same fixes.
- **Suggestions as you type.** Bracket suggests the keys an object can have, required ones first, and the
  values a key allows. Press Tab or Return to take one, or Escape to ask for them. On iPhone and iPad, they're
  above the keyboard. They work in schemas too.
- **Read a schema as an outline** with its types, descriptions, and requirements. Open a schema by
  itself, or select the attached one in the sidebar.
- **See what applies.** The inspector shows what the schema says about a value: its description, default,
  examples, and custom keywords such as `x-unit`. With `oneOf` or `anyOf`, that comes from the choice the
  value fits.
- **X-ray the tree.** Hold ⌥ in the tree to see what the schema allows in place of each value: its type
  and limits, or the values to choose from. Keys that could be there and aren't show up too, with a
  button to add each one. Let go to see your values again, or choose View > X-Ray to keep it on. On iPhone,
  iPad, and Apple Vision Pro, hold or tap the X-Ray button.
- **Look inside text.** When a schema gives a string a `contentMediaType` or `contentEncoding`, the
  inspector shows the JSON, text, or image inside. JSON is checked with its `contentSchema`, and
  problems are listed as warnings.
- **Edit the attached schema** in its Text view. The document is checked again as you type, and changes
  are saved to the schema's file. If the file also changed somewhere else, Bracket asks which to keep.
- **Check a schema** by opening it. Bracket checks it against its own rules, and finds references
  that lead nowhere.
- **Draft a schema** from a document with JSON > Draft Schema from Document…. It's a starting point:
  the sample shows what's there, not what's allowed. Edit it there, then attach it or save it. A draft
  that isn't saved as a file is kept with its document.

Bracket validates with JSON Schema Draft 2020-12, which it also assumes for a schema that doesn't
name a version. It shows schemas written for other versions as outlines, and says that it can't
validate with them.

### Schemas in several files

- **References to other files are followed**, and each file is listed under the schema in the sidebar. Select
  one to read it or edit it. The document is checked again when any of them changes.
- **Files are found by where they are, or by their `$id`.** When a schema calls itself
  `https://example.com/order.json` and refers to `address.json`, Bracket uses the `address.json` beside it. If
  Bracket can't read their folder, choose Allow Folder in the sidebar.
- **Files on the web are downloaded when you ask.** The button says which site Bracket will connect to. It
  downloads the schema, and any others it needs from the same site, and keeps a copy on your device. You can
  remove copies in Settings > Downloads. If a document names a schema on the web in `$schema`, you can
  download that the same way.
- **Go to Definition** (⌃⌘J) shows what a `$ref` leads to, in whichever file it is. On a Mac you can
  also hold ⌘, which highlights a reference or link under the pointer, and click it.
- **What can't be found is named**, and values that depend on it are listed as not checked. Everything else
  still is.
- **View JSON uses the files that Bracket downloaded**, and doesn't download any itself. It may not be able to
  read the others, and then it lists what it couldn't check.

## Colors

- **Themes.** Choose Bracket, High Contrast, Colorblind Safe, Monochrome, or Warm in Settings > Colors.
  To make your own, customize one: change any color, and make any part bold or italic.
- **Share a theme.** Themes are JSON files. Export one, edit it in Bracket, which marks mistakes as you
  type, then choose JSON > Use as Theme.
- **Recognized values.** Bracket shows a swatch beside a color such as `"#29ADB3"`, spells out dates
  and timestamps, and underlines links. You can turn each off.
- **From the schema.** Values that match the default are dimmed. Deprecated keys are crossed out, and
  keys the schema doesn't list are underlined.
- **Highlight rules** make values stand out, such as a `level` that's `error`. Add your own with JSON >
  Highlight Rules…, for every document or only those that use a schema. There are starter sets for logs,
  API responses, configuration, and translations.

## Shortcuts

Bracket adds these actions to the Shortcuts app. They take text or a file, and all but the last work
without opening Bracket.

| Action | Result |
|---|---|
| Validate JSON | Whether it's valid, its problems with their paths, and what the schema says about its values. A schema is optional |
| Get Value from JSON | The value at a path such as `items[2].price` |
| Set Value in JSON | The same JSON with one value changed |
| Format JSON | Formatted or minified JSON, with its keys sorted if you like |
| Compare JSON | The values that were added, removed, or changed |
| Draft Schema from JSON | A schema that describes the JSON |
| New Document from Clipboard | Opens what you copied in a new document |

## Large files

Bracket parses files off the main thread and builds rows only for what's on screen.

| On a Mac with Apple silicon | 100 MB, 6.5 million values |
|---|---|
| Parse | 0.2 s |
| Format | 0.3 s |
| Search | 0.02 s |
| Summarize | 0.4 s |
| Compare | 0.3 s |
| Draft a schema | 5.2 s |
| Validate | 12 s |

These are times for the engine in a release build. To measure yours, run
`swift run -c release bracket-bench 100` in `BracketCore`. Parsing that file takes about 650 MB of
memory.

Some things have limits:

- Text can be edited in documents up to 50 MB on a Mac and 5 MB on other devices. In bigger ones,
  read the text and edit in the tree.
- Text with a line longer than 50,000 bytes, such as minified JSON, can be edited after you
  format it. Lines longer than 5,000 characters aren't colored.
- Documents over 5 MB are validated when you choose JSON > Validate (⌘B), not as you type.
- A summary shows the first 5,000 places, such as `orders[].total`. Few documents have more.
- View JSON shows up to 5 MB. It checks up to 2 MB, with a schema of up to 1 MB. For more, share the JSON with
  Bracket.
- Files must be smaller than 2 GB, and values can be nested 512 deep.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| New from Clipboard (Mac) | ⌥⌘N |
| Jump To | ⌘K |
| Show as text or a tree | ⌘1 or ⌘2 |
| Show the summary, or a schema's outline | ⌘3 |
| See what the schema allows, in the tree (Mac) | Hold ⌥ |
| Find in text, or search the tree | ⌘F |
| Go to Definition, in a schema | ⌃⌘J |
| Next or previous problem | ⌘' or ⇧⌘' |
| Validate | ⌘B |
| Format | ⌃⇧I |
| Minify | ⌃⇧M |
| Sort Keys | ⌃⇧S |
| Copy Path | ⇧⌘C |
| Copy JSON Pointer | ⌥⌘C |
| Expand or Collapse | ⌥⌘] or ⌥⌘[ |
| Expand All or Collapse All | ⌥⌘→ or ⌥⌘← |
| Show or hide the inspector | ⌃⌘I |

They also work with a keyboard connected to iPad, iPhone, or Apple Vision Pro.

## Privacy

Bracket collects nothing. It connects to the web only to download a schema when you choose Download, and
only to the site the button names. Like any website, that site sees your IP address. Bracket sends nothing
from your documents.

When you choose View JSON in Safari, Safari gives Bracket the text of that page. Bracket doesn't load the page
again, and deletes the text when you close View JSON.

On the Mac, Bracket runs in the App Sandbox and reads only the files and folders you choose.

## Requirements

macOS 27, iOS 27, iPadOS 27, or visionOS 27. The Mac app needs Apple silicon.

## Build, run, and test

You need Xcode 27. No Apple Developer account is required: the Mac app is signed to run locally.

```sh
# The Mac app
xcodebuild -project Bracket.xcodeproj -scheme Bracket -destination 'platform=macOS' \
  -derivedDataPath .build/DerivedData build
open .build/DerivedData/Build/Products/Debug/Bracket.app

# iPhone and iPad, or Apple Vision Pro
xcodebuild -project Bracket.xcodeproj -scheme Bracket \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/DerivedData build

# Engine tests
cd BracketCore && swift test
```

[CONTRIBUTING.md](CONTRIBUTING.md) has the checks that CI runs and where code lives.
[docs/release.md](docs/release.md) covers releases.
