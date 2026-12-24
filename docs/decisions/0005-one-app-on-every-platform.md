# 0005: One app on every platform

## Context

Bracket runs on Mac, iPhone, iPad, and Apple Vision Pro. Tablet showed that one target with
platform conditions works for an app like this.

## Decision

- One app target, with `#if os(…)` where platforms differ, and one engine package.
- SwiftUI for windows, sidebars, inspectors, sheets, and documents. AppKit and UIKit for the text
  editor and the rows of the tree, where speed and exact behavior matter.
- Each platform's own structure: windows and menus on the Mac; a sidebar and an inspector on iPad and
  Apple Vision Pro; one document filling the screen on iPhone, with the sidebar and inspector as
  sheets.
- On the Mac, one material sits behind the text and the tree. In dark mode macOS tints windows with the
  desktop picture, and a view with a background of its own looks gray beside the rest.
- The parts Bracket shares with Tablet are copied. A shared package can come later, when it's clear
  what stays the same.

## Consequences

- Fixes to shared parts, such as the Jump To panel, have to be made in both apps.
- Every change needs a build for three SDKs. CI does all of them.
