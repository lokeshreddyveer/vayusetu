#!/usr/bin/env python3
"""Fails unless the app and every extension target of the iPhone project ships a PrivacyInfo.xcprivacy that parses and declares no tracking."""
import plistlib, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
project = plistlib.loads((root / 'VayuSetu.xcodeproj/project.pbxproj').read_bytes())
objects = project['objects']
listed = set(objects[project['rootObject']]['targets'])      # an old target the project no longer lists is not built
problems = []
checked = 0
for key, target in objects.items():
    if key not in listed or target.get('isa') != 'PBXNativeTarget' or target.get('productType') not in ('com.apple.product-type.application', 'com.apple.product-type.app-extension'): continue
    files = [objects[objects[b]['fileRef']].get('path', '') for phase in target['buildPhases'] if objects[phase]['isa'] == 'PBXResourcesBuildPhase' for b in objects[phase]['files'] if 'fileRef' in objects[b]]
    manifests = [f for f in files if f.endswith('PrivacyInfo.xcprivacy')]
    if len(manifests) != 1: problems.append(f"{target['name']}: {len(manifests)} privacy manifests"); continue
    try: manifest = plistlib.loads((root / manifests[0]).read_bytes())
    except Exception as error: problems.append(f"{target['name']}: {manifests[0]} does not parse ({error})"); continue
    if manifest.get('NSPrivacyTracking') is not False or manifest.get('NSPrivacyCollectedDataTypes') != []: problems.append(f"{target['name']}: manifest declares tracking or collected data")
    for item in manifest.get('NSPrivacyAccessedAPITypes', []):
        if not item.get('NSPrivacyAccessedAPITypeReasons'): problems.append(f"{target['name']}: {item.get('NSPrivacyAccessedAPIType')} has no reason")
    checked += 1
if problems: print('\n'.join(problems), file=sys.stderr); sys.exit(1)
print(f'{checked} bundles have a valid privacy manifest')
