#!/usr/bin/env python3
"""Validate Bracket's launch localization files without Xcode.

This checks literal source-key coverage for common SwiftUI APIs, catalog
coverage, printf placeholder parity, and storefront field lengths. It does not
replace Xcode extraction, an actual localized launch, or a linguistic review.
"""
from collections import Counter
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent.parent
LANGUAGES = ("es", "de", "fr", "ja", "zh-Hans")
FORMAT = re.compile(r"%%|%(?:(\d+)\$)?(?:ll|l|hh|h)?[@diuoxXfFeEgGaAcCsSp]")
LITERALS = re.compile(
    r'(?:\b(?:Text|Button|Label|Toggle|Picker|TextField|Section|Menu|CommandMenu|'
    r'ContentUnavailableView|Window|SettingsLink|LocalizedStringResource|LabeledContent|Link|'
    r'GroupBox|NavigationLink|ProgressView)\(|\bString\(localized:\s*|'
    r'\.(?:help|navigationTitle|alert|confirmationDialog|accessibilityLabel|accessibilityHint|'
    r'setAccessibilityHelp|fileDialogConfirmationLabel|fileExporterFilenameLabel|'
    r'setAccessibilityLabel)\()\s*"([^"\n]*)"'
)

def signature(value):
    position = 0
    result = Counter()
    for match in FORMAT.finditer(value):
        if match.group() == "%%":
            continue
        position += 1
        result[(int(match.group(1) or position), re.sub(r"^%\d+\$", "%", match.group()))] += 1
    return result

def units(item):
    if isinstance(item, dict):
        if "stringUnit" in item:
            yield item["stringUnit"]
        else:
            for value in item.values():
                yield from units(value)

def check_catalog(path):
    catalog = json.loads(path.read_text())
    assert catalog["sourceLanguage"] == "en"
    for key, entry in catalog["strings"].items():
        loc = entry["localizations"]
        source = list(units(loc.get("en", {}))) or [{"value": key}]
        for lang in LANGUAGES:
            translated = list(units(loc[lang]))
            assert translated, (path, key, lang, "missing")
            for unit in translated:
                assert unit["state"] == "translated" and unit["value"], (path, key, lang)
                assert any(signature(unit["value"]) == signature(s["value"]) for s in source), (path, key, lang, "format")
    print(f"{path.name}: {len(catalog['strings'])} entries in all five languages")
    return catalog["strings"]

def check_literal_coverage(strings):
    keys = set()
    for folder in ("Bracket", "ViewJSON"):
        for path in (ROOT / folder).rglob("*.swift"):
            for match in LITERALS.finditer(path.read_text()):
                key = match.group(1)
                if "\\(" not in key and any(c.isalpha() for c in key):
                    keys.add(key)
    missing = keys - strings.keys()
    assert not missing, f"Missing directly referenced keys: {sorted(missing)}"
    print(f"{len(keys)} directly referenced literal keys covered (heuristic; Xcode extraction still required)")

def check_core_diagnostics():
    folder = ROOT / "BracketCore/Sources/BracketCore"
    quoted = r'"(?:[^"\\]|\\.)*"'
    record = re.compile(rf"^({quoted}) = ({quoted});$")
    diagnostics = {}
    for lang in ("en", *LANGUAGES):
        path = folder / "Resources" / f"{lang}.lproj" / "Diagnostics.strings"
        table = {}
        for line in path.read_text().splitlines():
            if not line or line.startswith("//"):
                continue
            match = record.fullmatch(line)
            assert match, (lang, line)
            key, value = (json.loads(part) for part in match.groups())
            assert key not in table, (lang, key, "duplicate")
            assert signature(key) == signature(value), (lang, key, "format")
            assert value or not key.strip(), (lang, key, "empty")
            table[key] = value
        diagnostics[lang] = table
    # The package uses English keys as text fallbacks, not special identifiers.
    source = diagnostics["en"]
    assert all(key == value for key, value in source.items())
    for lang, table in diagnostics.items():
        assert table.keys() == source.keys(), (lang, "missing or extra diagnostic keys")
    keys = {" ", ", "}
    pattern = re.compile(
        rf'CoreStrings\.(?:text|message)\(\s*(?:[^"]*?\?\s*)?({quoted})(?:\s*:\s*({quoted}))?'
    )
    for name in ("JSONParser.swift", "ProblemTranslator.swift"):
        for match in pattern.finditer((folder / name).read_text()):
            keys.update(json.loads(part) for part in match.groups() if part)
    assert keys == source.keys(), (keys - source.keys(), source.keys() - keys)
    print(f"{len(keys)} package diagnostic templates and separators in all five languages")

def check_metadata():
    for locale in ("es-ES", "de-DE", "fr-FR", "ja", "zh-Hans"):
        text = (ROOT / "docs/app-store-localizations" / f"{locale}.md").read_text()
        fields = []
        for line in text.splitlines():
            if line.startswith("- "):
                sep = next(s for s in (" : ", ": ", "：") if s in line)
                fields.append(line.split(sep, 1)[1])
        assert len(fields) == 4, locale
        name, subtitle, promo, keywords = fields
        assert len(name) <= 30 and len(subtitle) <= 30, locale
        assert len(promo) <= 170 and len(keywords.encode()) <= 100, locale
        assert len(text.split("\n## ", 1)[1].split("\n", 1)[1].strip()) <= 4000, locale
        print(f"{locale}: storefront fields within length limits")

strings = check_catalog(ROOT / "Bracket/Localizable.xcstrings")
check_catalog(ROOT / "ViewJSON/InfoPlist.xcstrings")
check_literal_coverage(strings)
check_core_diagnostics()
check_metadata()
