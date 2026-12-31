#!/usr/bin/env python3
"""Checks that every translated language has every string the compiler found, and no others.

Usage: check-strings.py <folder of .stringsdata files from -emit-localized-strings>
"""
import glob, json, os, re, sys

found = set()
for path in glob.glob(os.path.join(sys.argv[1], "**/*.stringsdata"), recursive=True):
    if os.path.basename(path).split(".")[0] in ("DemoDriver", "EditCheck", "SettingsPictures", "TuningView"):
        continue
    for table in json.load(open(path))["tables"].values():
        found.update(entry["key"] for entry in table)
found.discard("")
if not found:
    sys.exit("The compiler wrote no strings")

bad = False
support = os.path.join(os.path.dirname(__file__), "../Support/Languages")
for path in sorted(glob.glob(os.path.join(support, "*.lproj/Localizable.strings"))):
    language = path.split("/")[-2]
    if language == "en.lproj":
        continue
    keys = {re.sub(r"\\(.)", r"\1", k) for k in re.findall(r'^"((?:[^"\\]|\\.)*)" = ', open(path).read(), re.M)}
    missing, extra = sorted(found - keys), sorted(keys - found)
    print(f"{language}: {len(keys)} strings, {len(missing)} missing, {len(extra)} unused")
    if language == "de.lproj":
        for k in missing: print("  missing:", k)
        for k in extra: print("  unused: ", k)
    bad = bad or bool(missing or extra)
sys.exit(1 if bad else 0)
