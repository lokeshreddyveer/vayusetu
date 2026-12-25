#!/usr/bin/env python3
"""Prints a signed vayusetu:// link. Usage: sign-link.py 'vayusetu://protection/both/off'

The link key is read here, inside this process, and never put on a command line. The link carries only a timestamp, a one-time
nonce and an HMAC of the request (see macos/Sources/LinkSignature.swift for the exact text that is signed)."""
import hashlib, hmac, os, secrets, sys, time
from urllib.parse import urlsplit

KEY_FILE = os.environ.get("VAYU_LINK_KEY_FILE") or os.path.expanduser("~/Library/Application Support/VayuSetuVPN/link-token")

def canonical(url, stamp, nonce):
    parts = urlsplit(url)
    rest = []
    for item in parts.query.split("&"):
        if item and item.split("=", 1)[0] not in ("sig", "ts", "nonce"):
            rest.append((item.split("=", 1)[0], item))
    if len({k for k, _ in rest}) != len(rest):
        raise SystemExit("repeated query names cannot be signed")
    query = "&".join(item for _, item in sorted(rest, key=lambda pair: pair[0].encode()))
    return "\n".join(["vayusetu-link-v1", (parts.hostname or "").lower(), parts.path, stamp, nonce, query])

def sign(url, key):
    stamp, nonce = str(int(time.time())), secrets.token_hex(16)
    sig = hmac.new(key, canonical(url, stamp, nonce).encode(), hashlib.sha256).hexdigest()
    parts = urlsplit(url)
    if parts.fragment:
        raise SystemExit("a link with a fragment cannot be signed")
    joiner = "&" if parts.query else "?"
    return f"{url}{joiner}ts={stamp}&nonce={nonce}&sig={sig}"

if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    try:
        key = open(KEY_FILE, "rb").read().strip()
    except OSError:
        key = b""
    if len(key) < 32:
        raise SystemExit("no link key yet: start VayuSetu once so it can create it")
    print(sign(sys.argv[1], key))
