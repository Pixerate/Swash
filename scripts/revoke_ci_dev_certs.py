#!/usr/bin/env python3
"""Revokes the Apple Development certificate a CI run created for itself (GOTCHAS #190).

With automatic signing, `xcodebuild -allowProvisioningUpdates` on a fresh runner finds no
development identity in its keychain, so it asks the App Store Connect API for a new one
("Apple Development: Created via API"). The runner's keychain is deleted at the end of the
job, so each release used to leave one more certificate behind, and Apple caps how many a
team can have.

This revokes only certificates that are all of these:
  - type DEVELOPMENT, named "Apple Development: Created via API";
  - present in the given keychain (matched by SHA-1), so created for this runner.

  scripts/revoke_ci_dev_certs.py --keychain <path> [--dry-run]

Needs API_KEY_PATH, APP_STORE_CONNECT_KEY_ID and APP_STORE_CONNECT_ISSUER_ID, and an Admin
key (revoking a certificate needs it). Uses only the standard library and `openssl`.
"""

import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

API = "https://api.appstoreconnect.apple.com"
CI_NAME = "Apple Development: Created via API"


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(der: bytes) -> bytes:
    """An ECDSA DER signature (SEQUENCE of two INTEGERs) as raw r||s, 32 bytes each."""
    assert der[0] == 0x30
    i = 2 if der[1] < 0x80 else 3
    parts = []
    for _ in range(2):
        assert der[i] == 0x02
        length = der[i + 1]
        value = der[i + 2 : i + 2 + length]
        parts.append(value[-32:].rjust(32, b"\0"))
        i += 2 + length
    return parts[0] + parts[1]


def token(key_path: str, key_id: str, issuer: str) -> str:
    now = int(time.time())
    header = b64url(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}).encode())
    payload = b64url(
        json.dumps({"iss": issuer, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}).encode()
    )
    signing_input = f"{header}.{payload}".encode()
    der = subprocess.run(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing_input, capture_output=True, check=True,
    ).stdout
    return f"{header}.{payload}.{b64url(der_to_raw(der))}"


def api(method: str, path: str, bearer: str):
    request = urllib.request.Request(API + path, method=method, headers={"Authorization": f"Bearer {bearer}"})
    with urllib.request.urlopen(request, timeout=60) as response:
        body = response.read()
        return json.loads(body) if body else None


def keychain_sha1s(keychain: str) -> set:
    out = subprocess.run(
        ["security", "find-certificate", "-a", "-Z", "-c", CI_NAME, keychain],
        capture_output=True, text=True,
    ).stdout
    return {m.upper() for m in re.findall(r"SHA-1 hash:\s*([0-9A-Fa-f]{40})", out)}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--keychain", required=True, help="the runner's signing keychain")
    parser.add_argument("--dry-run", action="store_true", help="list what would be revoked")
    args = parser.parse_args()

    try:
        key_path = os.environ["API_KEY_PATH"]
        key_id = os.environ["APP_STORE_CONNECT_KEY_ID"]
        issuer = os.environ["APP_STORE_CONNECT_ISSUER_ID"]
    except KeyError as missing:
        print(f"{missing} isn't set; nothing revoked.")
        return 0

    local = keychain_sha1s(args.keychain)
    if not local:
        print(f'No "{CI_NAME}" certificate in {args.keychain}; nothing to revoke.')
        return 0

    bearer = token(key_path, key_id, issuer)
    certificates = api("GET", "/v1/certificates?filter[certificateType]=DEVELOPMENT&limit=200", bearer)["data"]
    revoked = 0
    for certificate in certificates:
        attributes = certificate["attributes"]
        if attributes.get("name") != CI_NAME:
            continue
        sha1 = hashlib.sha1(base64.b64decode(attributes["certificateContent"])).hexdigest().upper()
        if sha1 not in local:
            continue
        label = f'{certificate["id"]} (serial {attributes.get("serialNumber")}, expires {attributes.get("expirationDate", "")[:10]})'
        if args.dry_run:
            print(f"Would revoke {label}.")
        else:
            api("DELETE", f'/v1/certificates/{certificate["id"]}', bearer)
            print(f"Revoked {label}.")
        revoked += 1
    if revoked == 0:
        print("This keychain's development certificate isn't in App Store Connect; nothing to revoke.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (urllib.error.URLError, subprocess.CalledProcessError, KeyError, ValueError) as error:
        # Never fail a release over clean-up.
        print(f"::warning::Couldn't revoke this run's development certificate: {error}")
        sys.exit(0)
