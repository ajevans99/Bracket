# Contributing to Bracket

Thanks for helping build a native JSON app for Mac, iPhone, iPad, and Apple Vision Pro.

## Set up

Install Xcode 27.3 or later, and open `Bracket.xcodeproj`. Xcode 27.0 builds the app too, but the
project file check needs 27.3. The Mac app is signed to run locally, so you don't need a developer
account. To run on a device, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and set
your team.

## Test and check

CI runs these on every pull request:

```sh
(cd BracketCore && swift test)    # The engine, in about a second
Scripts/format.sh --lint          # Formatting; run without --lint to fix it
Scripts/check-project-format.sh   # The project file is in canonical form
```

It also builds the app in the Release configuration for all three platforms. `ci.yml` has the
commands.

These launch arguments open Bracket in a particular state:

| Argument | Effect |
|---|---|
| `-BracketOpenSample YES` | Opens the sample order and its schema (Mac) |
| `-BracketMode text`, `tree`, `summary`, or `outline` | Opens documents that way |
| `-BracketInspector YES` | Shows the inspector |
| `-BracketShow palette`, `navigator`, `draft`, `settings`, `schema`, `compare`, `problem`, or `xray` | Shows that when a document opens |
| `-BracketAsksForFolders YES` | Treats Bracket's own files as if they needed permission, to try that in the simulator |

In the simulator, creating a document sometimes ends with "Unable to Import Document
(DocumentManager error 1)". The document is saved, and opens from Recents. In the log, the system's
document browser can't resolve its own bookmark to the new file. The cause isn't known, and it hasn't
been tried on a device.

To try View JSON, run Bracket in a simulator, open some JSON in Safari, such as
`https://api.github.com/repos/apple/swift-collections`, and tap Share.

For large files, `bracket-bench` measures the engine and can write the file it uses:

```sh
cd BracketCore && swift run -c release bracket-bench 100 --write /tmp/big.json
```

## Where code lives

| Folder | Contents |
|---|---|
| `BracketCore` | The engine: parsing, positions, formatting, search, comparison, schemas, and validation. No UI. |
| `Bracket/Model` | What a window shows, and the work behind it. Start with `DocumentSession.swift`. |
| `Bracket/Document` | Reading and writing files |
| `Bracket/Editor` | The text editor, on AppKit and UIKit |
| `Bracket/Tree` | Rows for the tree and the read-only text view, on AppKit and UIKit |
| `Bracket/Summary` | The summary, and what the inspector says about a row in it |
| `Bracket/Theme` | Themes, highlight rules, and what they apply to |
| `Bracket/Schema`, `Compare`, `Palette`, `Inspector`, `Views` | The rest of the interface, in SwiftUI |
| `Bracket/Platform` | What differs between AppKit and UIKit |
| `ViewJSON` | View JSON, the action in the share sheet. It's built from the files in `Bracket` too. |
| `Config` | Build settings. Change them here, not in the project file. |

## Guidelines

- Put anything that isn't about views in `BracketCore`, with tests.
- Keep work that grows with the document off the main actor, and make it stop when it's canceled.
- Use the system's controls, materials, and sheets rather than drawing your own.
- Check changes to the interface in light and dark mode, and on every platform they affect.
- Keep the files in `Bracket` working in View JSON, which can't open links or use `UIApplication.shared`. If one
  can't be, uncheck ViewJSON for it under Target Membership in Xcode.
- Write interface text in Apple's style: short, active, and specific.
- Bracket goes online only to download a schema that someone asked for, in `SchemaDownloads.swift`. Anything
  more needs a decision record first.
- Record choices that are hard to reverse in [docs/decisions](docs/decisions/README.md).
