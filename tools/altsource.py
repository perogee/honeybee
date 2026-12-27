"""Prints the source file for AltStore, SideStore and LiveContainer.

altsource.py <version> <notes> <ipa>
"""

import datetime
import json
import os
import sys

version, notes, ipa = sys.argv[1:4]
repo = "https://github.com/perogee/honeybee"
raw = "https://raw.githubusercontent.com/perogee/honeybee"
icon = f"{raw}/gh-pages/icon.png"
url = f"{repo}/releases/download/v{version}/Honeybee.ipa"
date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
description = "A 3DS emulator meant to run on iOS."
size = os.path.getsize(ipa)

app = {
    "name": "Honeybee",
    "bundleIdentifier": "io.github.perogee.honeybee",
    "developerName": "perogee",
    "subtitle": "3DS emulator",
    "localizedDescription": description,
    "iconURL": icon,
    "tintColor": "f7b32b",
    "category": "games",
    "versions": [
        {
            "version": version,
            "buildVersion": version,
            "date": date,
            "localizedDescription": notes,
            "downloadURL": url,
            "size": size,
            "minOSVersion": "27.0",
        }
    ],
    "appPermissions": {"entitlements": [], "privacy": {}},
    # Older apps read these instead of "versions".
    "version": version,
    "versionDate": date,
    "versionDescription": notes,
    "downloadURL": url,
    "size": size,
}
source = {
    "name": "Honeybee",
    "identifier": "io.github.perogee.honeybee.source",
    "sourceURL": f"{raw}/gh-pages/source.json",
    "subtitle": "3DS emulator for iPhone and iPad",
    "description": description,
    "iconURL": icon,
    "website": "https://perogee.github.io/honeybee/",
    "tintColor": "f7b32b",
    "apps": [app],
    "news": [],
}
json.dump(source, sys.stdout, indent=2)
print()
