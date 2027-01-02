#!/usr/bin/env python3
"""Prints the AltStore source for an app file: altstore.py Info.plist CFDash.ipa"""
import datetime, json, os, plistlib, sys

info = plistlib.load(open(sys.argv[1], "rb"))
version = info["CFBundleShortVersionString"]
repo, site = "https://github.com/Jonas-Konrad/cfdash", "https://jonas-konrad.github.io/cfdash"
print(json.dumps({
    "name": "CFDash",
    "subtitle": "Your iPhone on the CFMOTO display",
    "iconURL": f"{site}/img/icon.png",
    "website": f"{site}/",
    "tintColor": "#FF8A3C",
    "apps": [{
        "name": "CFDash",
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": "Jonas Konrad",
        "subtitle": "Your iPhone on the CFMOTO display",
        "localizedDescription": "Map, navigation, music and ride data on the display of your CFMOTO, even when the iPhone is locked. "
                                "Compare routes from the fastest to as twisty as possible, get a round trip suggested, import GPX tours and see a warning before tight bends. "
                                "Independent open source project, not made or supported by CFMOTO.",
        "iconURL": f"{site}/img/icon.png",
        "tintColor": "#FF8A3C",
        "category": "utilities",
        "screenshots": [f"{site}/img/app-{n}.jpg" for n in ("loop", "plan", "ride", "pass")],
        "versions": [{
            "version": version,
            "buildVersion": info["CFBundleVersion"],
            "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "localizedDescription": f"What is new: {repo}/releases/tag/v{version}",
            "downloadURL": f"{repo}/releases/download/v{version}/CFDash.ipa",
            "size": os.path.getsize(sys.argv[2]),
            "minOSVersion": info["MinimumOSVersion"],
        }],
        # AltStore refuses the app if this list does not match the app file.
        "appPermissions": {
            "entitlements": ["com.apple.security.application-groups"],
            "privacy": {k: v for k, v in sorted(info.items()) if k.endswith("UsageDescription")},
        },
    }],
}, indent=2, ensure_ascii=False))
