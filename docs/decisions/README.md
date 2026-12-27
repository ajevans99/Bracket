# Decisions

Why Bracket works the way it does. Each record covers one choice: what led to it, what was decided,
and what follows. When a decision changes, add a record that replaces it.

| Record | Decision |
|---|---|
| [0001](0001-engine-and-positions.md) | Parse with our own engine, which knows where every value is |
| [0002](0002-validation.md) | Validate with swift-json-schema, one run at a time |
| [0003](0003-editing-and-large-files.md) | One text per document, and limits on editing it as text |
| [0004](0004-schemas-and-references.md) | Draft 2020-12 only. The part about never going online was replaced by 0012 |
| [0005](0005-one-app-on-every-platform.md) | One target for every platform, with AppKit and UIKit where they count |
| [0006](0006-editing-schemas.md) | Edit the attached schema in place, and never overwrite a change made elsewhere |
| [0007](0007-colors-and-meaning.md) | Red is for problems, color follows meaning, and a theme is a JSON file |
| [0008](0008-annotations.md) | Ask the validator which of a schema’s choices apply to a value |
| [0009](0009-documents-and-their-schemas.md) | One record per document, and find its schema again wherever it went |
| [0010](0010-typing-and-fixes.md) | Suggest and fix from the schema, with everything decided in the engine |
| [0011](0011-folding-and-pinned-lines.md) | Fold whole lines, and pin the keys that lead to what's on screen |
| [0012](0012-schemas-in-several-files.md) | Read a schema's other files as one with it, and download only when asked |
| [0013](0013-summary-and-x-ray.md) | Lay items on top of each other to see them all, and show the schema through the tree |
| [0014](0014-view-json-in-the-share-sheet.md) | Look at JSON from other apps with one action that never changes anything |
