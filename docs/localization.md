# Localization rollout

Bracket's main string catalog is in `Bracket/Localizable.xcstrings` and is shared
by the app and ViewJSON. The share action has its own
`ViewJSON/InfoPlist.xcstrings` for its display name. English remains the
development language. Spanish (`es`), German (`de`), French (`fr`), Japanese
(`ja`) and Simplified Chinese (`zh-Hans`) are additional project languages.

App Store copy is staged in [app-store-localizations](app-store-localizations).
The metadata folders use App Store Connect locale identifiers; no live listing
or screenshot changes are made by this PR. Keep the privacy and review notes in
[app-store.md](app-store.md), and retain screenshots until localized versions
have been captured on the shipped build.

## Code and translation conventions

- Use localized SwiftUI literal keys and `String(localized:)` for AppKit,
  accessibility, dynamic labels, and undo names. Interpolate user data as
  arguments rather than using the data as catalog keys.
- Preserve actual JSON, JSON Pointer, JSON Schema keywords, file names, schema
  identifiers, URLs, format names and code examples. A translated type label is
  never used as a type identifier.
- Use integer interpolation and string-catalog plural variations for counts
  where the language has different singular and plural rules. Preserve
  placeholder position and type when translating.
- Do not translate saved theme names or other persistent identifiers; localize
  a separate display label if adding built-in theme localization.
- Run `python3 Scripts/check-localizations.py` before committing catalog changes.

## Scope and release gate

This is a first substantial localization pass: direct SwiftUI labels, commands,
settings, navigator, schema controls, editor, tree, comparison, summary,
share action, common application messages, and several Shortcuts labels.
BracketCore now has an independent SwiftPM diagnostic string table shared by
the app and extension, covering syntax errors, syntax fix titles, and standard
validation errors/constraints. The package preserves English diagnostic identity
for deduplication, and only inserts user values as opaque string arguments.
Not every dynamically constructed string is yet covered. BracketCore reference
explanations, upstream validation fallback errors, schema preparation and
embedded-content messages, some schema-generated descriptions, validator fix
titles, built-in
theme display names, macOS native About panel prose, and some Shortcuts metadata,
parameter summaries and error descriptions still need separate localization
work. Leaving them in English does not change serialized output or user content.

Before release, build all supported platforms using the existing CI; export
Xcode localizations to reconcile actual compiler-extracted keys, especially
interpolated and AppIntents text. Review with native speakers and launch each
locale, including German text expansion and Japanese/Chinese line wrapping.
Exercise welcome/open sample, editor and tree including 0/1/2+ counts, schema
attachment + invalid document, key copy, comparison, settings, VoiceOver,
and share-sheet launch on iOS/visionOS. Verify the compiled app and extension
contain the new locale resources. Record the screenshots and any untranslated
developer-facing diagnostics separately. This draft is not release certification.
