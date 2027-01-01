#!/usr/bin/env python3
"""Succeeds if macOS's switch for a program's menu bar icon is on. Usage: bar-switch.py <path>"""
import os, plistlib, sys

folder = "~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist"
with open(os.path.expanduser(folder), "rb") as file:
    entries = plistlib.loads(plistlib.load(file)["trackedApplications"])
for owner, entry in zip(entries[::2], entries[1::2]):
    if owner.get("adhocBinary", {}).get("_0", {}).get("relative", "").endswith(sys.argv[1]):
        sys.exit(0 if entry["isAllowed"] else 1)
sys.exit("not listed")
