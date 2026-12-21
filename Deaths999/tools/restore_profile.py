#!/usr/bin/env python3
"""Restore the Deaths999 App Store provisioning profile from its base64 bundle.

The .mobileprovision is a binary (CMS-signed) file and cannot travel
through text-only push channels, so the repo carries it as a small
manifest profile/profile.json ({"file": ..., "sha256": ..., "parts": N,
...}) plus plain text part files profile/profile.b64.01 .. NN next to
this script, mirroring the app-icon bundle convention. This script
reassembles the profile and writes it to the repository root as
Deaths999_AppStore.mobileprovision (the path the CI workflow copies
into the runner's Provisioning Profiles folder), if it is missing or
its SHA-256 does not match the manifest. Run before building (CI does:
the workflow's icon-restore step also invokes this script, and the
workflow carries an explicit profile-restore step as well).
"""
import os, sys, json, base64, hashlib

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(SCRIPT_DIR))
BUNDLE_DIR = os.path.join(SCRIPT_DIR, "profile")


def load_payload(manifest):
    if "data_base64" in manifest:
        return base64.b64decode(manifest["data_base64"])
    prefix = manifest.get("part_prefix", "profile.b64.")
    chunks = []
    for i in range(1, int(manifest["parts"]) + 1):
        part_path = os.path.join(BUNDLE_DIR, "%s%02d" % (prefix, i))
        with open(part_path, encoding="utf-8") as f:
            chunks.append(f.read().strip())
    return base64.b64decode("".join(chunks))


def main():
    bundle_path = os.path.join(BUNDLE_DIR, "profile.json")
    with open(bundle_path, encoding="utf-8") as f:
        manifest = json.load(f)
    data = load_payload(manifest)
    digest = hashlib.sha256(data).hexdigest()
    if digest != manifest["sha256"]:
        print("ERROR: decoded profile hash mismatch", file=sys.stderr)
        return 1
    target = os.path.join(ROOT, manifest["file"])
    if os.path.exists(target):
        with open(target, "rb") as f:
            if hashlib.sha256(f.read()).hexdigest() == digest:
                print("profile already present and verified:", target)
                return 0
    with open(target, "wb") as f:
        f.write(data)
    print("profile restored:", target, len(data), "bytes, sha256", digest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
