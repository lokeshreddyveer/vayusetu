#!/usr/bin/env python3
"""Compares store fingerprints taken around a UI-test run.

    store-fingerprint-compare.py first.json second.json after.json

first and second are two fingerprints taken back to back before the run; the app's own start-up may change a value or two, and anything that
differs between them is reported as noise and left out. after is taken once the run has finished. The run is clean only when after matches second
everywhere else. Each file is Documents/store-fingerprint.json from `app --store-fingerprint` (copy it off the device or simulator after each launch)."""
import json, sys

def key_of(line):
    parts = line.split("|")
    return "|".join(parts[:3] if parts[0] == "keychain" else parts[:2])

def load(path):
    with open(path) as handle:
        return {key_of(line): line for line in json.load(handle)["lines"]}

if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    first, second, after = (load(path) for path in sys.argv[1:])
    noise = {k for k in set(first) | set(second) if first.get(k) != second.get(k)}
    changes = sorted(k for k in set(second) | set(after) if k not in noise and second.get(k) != after.get(k))
    print(f"entries: {len(second)}  noise between the two baselines: {len(noise)}")
    for key in sorted(noise):
        print("  noise:", key)
    if changes:
        print(f"FAIL: {len(changes)} real entries changed during the run")
        for key in changes:
            print("  ", key, "| before:", second.get(key, "(absent)")[-60:], "| after:", after.get(key, "(absent)")[-60:])
        raise SystemExit(1)
    print("PASS: the installed app's stores are identical before and after the run")
