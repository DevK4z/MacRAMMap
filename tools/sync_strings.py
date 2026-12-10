#!/usr/bin/env python3
"""Merge the strings the compiler found (.stringsdata) into Localizable.xcstrings.

- New keys are added; keys no longer used are removed.
- Vietnamese is the source language: every key gets a "vi" entry equal to
  the key itself, so vi.lproj always has a table.
- Existing English translations are kept; missing ones are listed.

usage: sync_strings.py <catalog.xcstrings> <stringsdata dir>
"""
import glob
import json
import os
import sys

catalog_path, data_dir = sys.argv[1], sys.argv[2]

keys = set()
for path in glob.glob(os.path.join(data_dir, "**", "*.stringsdata"), recursive=True):
    data = json.load(open(path, encoding="utf-8"))
    for entry in data.get("tables", {}).get("Localizable", []):
        keys.add(entry["key"])

if os.path.exists(catalog_path):
    catalog = json.load(open(catalog_path, encoding="utf-8"))
else:
    catalog = {"sourceLanguage": "vi", "strings": {}, "version": "1.0"}

old = catalog["strings"]
strings = {}
missing = []
for key in sorted(keys):
    entry = old.get(key, {})
    locs = entry.setdefault("localizations", {})
    locs["vi"] = {"stringUnit": {"state": "translated", "value": key}}
    if "en" not in locs:
        missing.append(key)
    strings[key] = entry

removed = sorted(set(old) - keys)
catalog["strings"] = strings
with open(catalog_path, "w", encoding="utf-8") as f:
    json.dump(catalog, f, ensure_ascii=False, indent=2, sort_keys=True)
    f.write("\n")

print(f"{len(strings)} strings, {len(removed)} removed, {len(missing)} without English")
for key in missing:
    print("  missing en:", json.dumps(key, ensure_ascii=False))
