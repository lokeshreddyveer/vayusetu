#!/usr/bin/env python3
"""Adds a privacy manifest (each is named PrivacyInfo.xcprivacy, as the bundle needs, in its own folder) to every Safari content blocker target and to the Live Activity target (the app and the tunnel already carry one).
Safe to run again: a target that already has the manifest is left alone."""
import hashlib, plistlib
from pathlib import Path

root = Path(__file__).resolve().parent.parent
path = root / 'VayuSetu.xcodeproj/project.pbxproj'
project = plistlib.loads(path.read_bytes())
objects = project['objects']
manifests = {'VayuSetuActivity': 'Configuration/ActivityPrivacy/PrivacyInfo.xcprivacy'}
for name in ('Ads', 'Privacy', 'Security', 'Social', 'Annoyances', 'Custom'):
    manifests['VayuSetuSafari' + name] = 'Configuration/SafariPrivacy/PrivacyInfo.xcprivacy'

def ident(label): return hashlib.sha1(('vayusetu-extension-privacy-' + label).encode()).hexdigest()[:24].upper()
changed = 0
for key, target in list(objects.items()):
    if target.get('isa') != 'PBXNativeTarget' or target.get('name') not in manifests: continue
    relative = manifests[target['name']]
    reference = ident('ref-' + relative)
    objects.setdefault(reference, {'isa': 'PBXFileReference', 'lastKnownFileType': 'text.xml', 'path': relative, 'sourceTree': 'SOURCE_ROOT'})
    build = ident('build-' + target['name'])
    if build in objects: continue
    objects[build] = {'isa': 'PBXBuildFile', 'fileRef': reference}
    phase = ident('phase-' + target['name'])
    objects[phase] = {'isa': 'PBXResourcesBuildPhase', 'buildActionMask': 2147483647, 'files': [build], 'runOnlyForDeploymentPostprocessing': 0}
    target['buildPhases'].append(phase)
    changed += 1
if changed:
    path.write_bytes(plistlib.dumps(project, sort_keys=False))
print(f'{changed} target(s) updated')
