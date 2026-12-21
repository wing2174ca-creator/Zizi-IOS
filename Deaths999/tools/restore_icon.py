#!/usr/bin/env python3
"""Restore the Deaths999 build assets (app icon, then provisioning profile).

The 1024x1024 app icon is a binary PNG and cannot travel through
text-only push channels, so the repo carries it as a small manifest
icon-1024.json ({"file": ..., "sha256": ..., "parts": N, ...}) plus plain
text part files icon-1024.b64.01 .. icon-1024.b64.NN, each holding a slice
of the base64 payload. This script reassembles and writes the PNG if it
is missing or its SHA-256 does not match the manifest. Run before
building (CI does).

After the icon, this script also runs restore_profile.py (same folder)
so the App Store provisioning profile is reassembled at the repo root
before the signing step; the .mobileprovision is binary for the same
reason and travels as a base64 bundle too.
"""
import os, sys, json, base64, hashlib, subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
APPICON_DIR = os.path.join(
    ROOT, "Deaths999", "Deaths999", "Assets.xcassets", "AppIcon.appiconset")


def load_payload(manifest):
    if "data_base64" in manifest:
        return base64.b64decode(manifest["data_base64"])
    prefix = manifest.get("part_prefix", "icon-1024.b64.")
    chunks = []
    for i in range(1, int(manifest["parts"]) + 1):
        part_path = os.path.join(APPICON_DIR, "%s%02d" % (prefix, i))
        with open(part_path, encoding="utf-8") as f:
            chunks.append(f.read().strip())
    return base64.b64decode("".join(chunks))


def main():
    bundle_path = os.path.join(APPICON_DIR, "icon-1024.json")
    with open(bundle_path, encoding="utf-8") as f:
        manifest = json.load(f)
    data = load_payload(manifest)
    digest = hashlib.sha256(data).hexdigest()
    if digest != manifest["sha256"]:
        print("ERROR: decoded icon hash mismatch", file=sys.stderr)
        return 1
    target = os.path.join(APPICON_DIR, manifest["file"])
    if os.path.exists(target):
        with open(target, "rb") as f:
            if hashlib.sha256(f.read()).hexdigest() == digest:
                print("icon already present and verified:", target)
                return 0
    with open(target, "wb") as f:
        f.write(data)
    print("icon restored:", target, len(data), "bytes, sha256", digest)
    return 0


def restore_profile_too():
    sibling = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                           "restore_profile.py")
    if not os.path.exists(sibling):
        print("note: restore_profile.py not found, skipping profile restore")
        return 0
    return subprocess.call([sys.executable, sibling])


if __name__ == "__main__":
    rc = main()
    if rc != 0:
        sys.exit(rc)
    sys.exit(restore_profile_too())
