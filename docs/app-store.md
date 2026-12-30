# App Store listing

What to enter in App Store Connect. The Mac, iPhone and iPad, and Apple Vision Pro versions share
one app record. [release.md](release.md) covers sending builds.

| Field | Value |
|---|---|
| Name | Bracket: JSON Editor |
| Subtitle | Format, compare, and validate |
| Bundle ID | `us.atlasapps.apps.bracket` |
| SKU | `us.atlasapps.apps.bracket` |
| Primary language | English (U.S.) |
| Category | Developer Tools; secondary: Productivity |
| Price | Free, in every country and region |
| Copyright | 2026 Atlas Apps LLC |
| Privacy policy | https://ajevans.dev/bracket/privacy/ |
| Support URL | https://ajevans.dev/bracket/support/ |
| Marketing URL | https://ajevans.dev/bracket/ |
| License | Apple’s standard license agreement |

## Promotional text

Find what’s wrong in your JSON. Read it as text or a tree, edit it, and check it against a JSON Schema as you type, in a free, native app.

## Keywords

schema,validator,formatter,viewer,minify,pretty print,tree,diff,api,developer,lint,pointer,sort

## Description

```text
Bracket is a native editor for JSON. Read a file as text or as a tree, edit it, and check it against a JSON Schema as you type.

READ AND EDIT
• Switch between text and a tree without losing your place.
• Format, minify, or sort keys, and undo it in one step.
• Jump to any key or path, and copy a value’s path or JSON Pointer.
• Keep long numbers and the order of keys exactly as you wrote them.
• Get a warning when a key is repeated.
• On iPhone, iPad, and Apple Vision Pro, look at JSON from Safari, Mail, and other apps: tap Share, then View JSON.

CHECK WITH A SCHEMA
• Attach a JSON Schema, and see problems as you type.
• Select a problem to go to the value and the rule it broke.
• Read a schema as an outline, with its types and descriptions.
• Check the schema itself, or draft one from a sample document.
• Use schemas that are split into several files, or download them from the web.

COMPARE
• See which values were added, removed, or changed between two files.
• Spacing and the order of keys don’t count as differences.

MAKE IT YOURS
• Choose from five themes, including High Contrast and Colorblind Safe, or make your own.
• See color swatches, readable dates, and links beside the values.
• Highlight what matters to you, such as errors in a log.

AUTOMATE
• Validate, format, compare, and change JSON in Shortcuts.

PRIVATE
Bracket collects nothing, and has no accounts or ads. It goes online only when you choose to download a schema. It’s open source.

Bracket validates with JSON Schema Draft 2020-12. It shows schemas written for other versions as outlines.
```

## App privacy

Answer **No, we do not collect data from this app**. The privacy label then says Data Not Collected.
Downloading a schema someone chose doesn’t change that: nothing is sent to us, and nothing from their
documents is sent to anyone.

## Age rating and content rights

Answer No or None to everything, which gives a rating of 4+. For content rights, answer that Bracket doesn’t contain, show, or access third-party content.

## Export compliance

The builds set `ITSAppUsesNonExemptEncryption` to `NO`, so App Store Connect doesn’t ask. Bracket
uses only the system’s HTTPS, which is exempt, to download schemas.

## Review notes

Use a contact name and phone number you can answer. No sign-in is needed.

```text
Bracket is an editor for JSON files. No account is needed. The app connects to the web only when someone chooses Download beside a JSON Schema in the sidebar, and only to the site named there.

To try it without a file of your own:
• Mac: click Open Sample in the welcome window.
• iPhone and iPad: tap New from Sample when Bracket opens.
• Apple Vision Pro: in the document browser, open Order in On My Apple Vision Pro > Bracket.

The sample is an order with four mistakes, which its schema finds. Select one in the sidebar to go to it.

To try View JSON on iPhone, iPad, or Apple Vision Pro, open https://api.github.com/repos/apple/swift-collections in Safari, tap Share, then tap View JSON. It shows the page that Safari loaded, and makes no connections itself.
```

## Screenshots

| Platform | Size |
|---|---|
| Mac | 2880 × 1800 |
| iPhone 6.9-inch | 1320 × 2868 |
| iPad 13-inch | 2752 × 2064 |
| Apple Vision Pro | 3840 × 2160 |

In this order: a problem and its rule, the tree, a schema’s outline, a comparison.

For localized storefront copy, see [the localization drafts](app-store-localizations) and [rollout guide](localization.md).
