#!/usr/bin/env python3
"""Integrity check for the assembled iOS webapp bundle.

Usage: check_assets.py <bundle-dir> <source-dir>

Checks (any failure exits non-zero and lists every problem found):
  1. References: every literal fetch('...') / fetch("...") relative target
     found in the bundle's JS files and index.html must exist in the bundle.
  2. Key sets: for every media pack in the source dir (classified with the
     same rules as restore_assets.py; the named non-media packs sx.json /
     olx.json are skipped, as are the packs build_webapp.py excludes as
     obsolete), the source pack's key set must equal the bundle index's key
     set exactly. hair392-masks.json is compared by nested "m" leaf paths.
  3. Paths: every path value in a bundle media-pack index must point to a
     real file inside the bundle with size > 0.
  4. No residue: no bundle media-pack index JSON may still contain the
     substring ';base64,'.
  5. Orphans (report only, never a failure): files under assets/ that no
     index references.

Exit code 0 and a statistics summary when everything passes.
"""
import json, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import restore_assets

try:
    import build_webapp
    OBSOLETE = set(getattr(build_webapp, "OBSOLETE", set()))
except Exception:
    OBSOLETE = set()

SKIP_NAMES = set(restore_assets.SKIP_NAMES)
MAX_PATH_LEN = 1024


def is_relative_target(t):
    if not t or len(t) > MAX_PATH_LEN:
        return False
    if t.startswith(("http://", "https://", "//", "/", "data:", "blob:", "#")):
        return False
    return True


def scan_fetch_targets(path):
    """Fixed-string scan for fetch('...') / fetch("...") literal targets."""
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    targets = []
    i = 0
    while True:
        j = text.find("fetch(", i)
        if j < 0:
            break
        k = j + len("fetch(")
        while k < len(text) and text[k] in " \t\r\n":
            k += 1
        if k < len(text) and text[k] in "'\"":
            quote = text[k]
            end = text.find(quote, k + 1)
            if end >= 0:
                # Only a full literal target: the quoted string must be
                # immediately followed by ')' (fetch('a'+b) is dynamic).
                m = end + 1
                while m < len(text) and text[m] in " \t\r\n":
                    m += 1
                if m < len(text) and text[m] == ")":
                    targets.append(text[k + 1:end])
                i = end + 1
                continue
        i = j + len("fetch(")
    return targets


def nested_media_leaves(data, media_only):
    """Map leaf-path tuple -> 'm' value for every dict node holding an 'm'.

    media_only=True (source side): only leaves whose 'm' decodes as media
    (restore_assets.split_value) count. media_only=False (bundle side):
    every leaf whose 'm' is a string counts.
    """
    leaves = {}

    def walk(node, path):
        if isinstance(node, dict):
            if "m" in node:
                v = node.get("m")
                if media_only:
                    if restore_assets.split_value(v) is not None:
                        leaves[path] = v
                elif isinstance(v, str):
                    leaves[path] = v
            for k, v in node.items():
                walk(v, path + (str(k),))
        elif isinstance(node, list):
            for idx, v in enumerate(node):
                walk(v, path + (str(idx),))

    walk(data, ())
    return leaves


def classify_source_pack(data):
    """Return ('flat', keys) / ('nested', leaf_paths) for a media pack,
    or None for a non-media pack. Mirrors restore_assets.restore()."""
    if isinstance(data, dict) and data and all(isinstance(v, str) for v in data.values()):
        probe = [restore_assets.split_value(v) for v in data.values()]
        if all(p is None for p in probe):
            return None
        return ("flat", set(data.keys()))
    if isinstance(data, dict):
        leaves = nested_media_leaves(data, media_only=True)
        if not leaves:
            return None
        return ("nested", set(leaves.keys()))
    return None


def main():
    if len(sys.argv) != 3:
        print("usage: check_assets.py <bundle-dir> <source-dir>", file=sys.stderr)
        return 2
    bundle, source = sys.argv[1], sys.argv[2]
    problems = []
    if not os.path.isdir(bundle):
        print(f"FAIL: bundle dir not found: {bundle}")
        return 1
    if not os.path.isdir(source):
        print(f"FAIL: source dir not found: {source}")
        return 1

    stats = {"fetch_refs": 0, "fetch_unique": 0, "packs": 0,
             "keys": 0, "paths": 0, "skipped_nonmedia": 0, "skipped_obsolete": 0}
    referenced_assets = set()

    # ---- 1. fetch() literal references -------------------------------------
    ref_files = []
    for root, dirs, names in os.walk(bundle):
        dirs.sort()
        for name in sorted(names):
            if name.endswith(".js") or name == "index.html":
                ref_files.append(os.path.join(root, name))
    missing_refs = {}
    unique_targets = set()
    for path in ref_files:
        rel = os.path.relpath(path, bundle)
        for target in scan_fetch_targets(path):
            stats["fetch_refs"] += 1
            if not is_relative_target(target):
                continue
            clean = target.split("?")[0].split("#")[0]
            unique_targets.add(clean)
            if not os.path.isfile(os.path.join(bundle, clean)):
                missing_refs.setdefault(clean, []).append(rel)
    stats["fetch_unique"] = len(unique_targets)
    for target in sorted(missing_refs):
        problems.append(f"[引用] fetch 目標不存在: {target} "
                        f"(引用於 {', '.join(sorted(set(missing_refs[target])))})")

    # ---- 2-4. per media pack: key sets, paths, base64 residue --------------
    for name in sorted(os.listdir(source)):
        if not name.endswith(".json"):
            continue
        src_path = os.path.join(source, name)
        if not os.path.isfile(src_path):
            continue
        if name in SKIP_NAMES:
            stats["skipped_nonmedia"] += 1
            continue
        if name in OBSOLETE:
            stats["skipped_obsolete"] += 1
            continue
        try:
            with open(src_path, encoding="utf-8") as f:
                src_data = json.load(f)
        except Exception as e:
            problems.append(f"[鍵集合] 來源包無法解析: {name}: {e}")
            continue
        classified = classify_source_pack(src_data)
        if classified is None:
            stats["skipped_nonmedia"] += 1
            continue
        kind, src_keys = classified
        stats["packs"] += 1
        stats["keys"] += len(src_keys)

        dst_path = os.path.join(bundle, name)
        if not os.path.isfile(dst_path):
            problems.append(f"[鍵集合] 產物缺少媒體包索引: {name} (來源鍵數 {len(src_keys)})")
            continue
        with open(dst_path, encoding="utf-8") as f:
            raw_text = f.read()
        if ";base64," in raw_text:
            problems.append(f"[殘留] 產物索引仍含 ';base64,': {name}")
        try:
            dst_data = json.loads(raw_text)
        except Exception as e:
            problems.append(f"[鍵集合] 產物索引無法解析: {name}: {e}")
            continue

        if kind == "flat":
            if not isinstance(dst_data, dict):
                problems.append(f"[鍵集合] 產物索引不是物件: {name}")
                continue
            dst_keys = set(dst_data.keys())
            entries = list(dst_data.items())
        else:
            if not isinstance(dst_data, dict):
                problems.append(f"[鍵集合] 產物索引不是物件: {name}")
                continue
            dst_leaves = nested_media_leaves(dst_data, media_only=False)
            dst_keys = set(dst_leaves.keys())
            entries = [("/".join(p), v) for p, v in dst_leaves.items()]

        if src_keys != dst_keys:
            def fmt(s):
                return "/".join(s) if isinstance(s, tuple) else str(s)
            only_src = sorted(fmt(k) for k in src_keys - dst_keys)
            only_dst = sorted(fmt(k) for k in dst_keys - src_keys)
            for k in only_src:
                problems.append(f"[鍵集合] {name}: 來源有而產物索引缺少鍵: {k}")
            for k in only_dst:
                problems.append(f"[鍵集合] {name}: 產物索引多出鍵: {k}")

        for key, value in entries:
            stats["paths"] += 1
            if not isinstance(value, str) or not value:
                problems.append(f"[路徑] {name} 鍵 {key}: 值不是路徑字串: {value!r}")
                continue
            referenced_assets.add(value.replace(os.sep, "/"))
            if len(value) > MAX_PATH_LEN:
                problems.append(f"[路徑] {name} 鍵 {key}: 路徑值異常過長，不是有效路徑")
                continue
            full = os.path.join(bundle, value)
            if not os.path.isfile(full):
                problems.append(f"[路徑] {name} 鍵 {key}: 檔案不存在: {value}")
            elif os.path.getsize(full) <= 0:
                problems.append(f"[路徑] {name} 鍵 {key}: 檔案大小為 0: {value}")

    # ---- 5. orphans under assets/ (report only) ----------------------------
    orphans = []
    assets_root = os.path.join(bundle, "assets")
    total_asset_files = 0
    if os.path.isdir(assets_root):
        for root, dirs, names in os.walk(assets_root):
            dirs.sort()
            for fn in sorted(names):
                rel = os.path.relpath(os.path.join(root, fn), bundle).replace(os.sep, "/")
                total_asset_files += 1
                if rel not in referenced_assets:
                    orphans.append(rel)

    # ---- report -------------------------------------------------------------
    print(f"引用檢查: fetch 字面引用 {stats['fetch_refs']} 次, 不重複相對目標 {stats['fetch_unique']} 個")
    print(f"媒體包: {stats['packs']} 個 (略過非媒體 {stats['skipped_nonmedia']} 個, "
          f"略過組裝排除的舊包 {stats['skipped_obsolete']} 個)")
    print(f"鍵總數: {stats['keys']}, 索引路徑總數: {stats['paths']}")
    print(f"孤兒報告: assets/ 檔案共 {total_asset_files} 個, 未被任何索引引用 {len(orphans)} 個")
    for rel in orphans[:20]:
        print(f"  孤兒: {rel}")
    if len(orphans) > 20:
        print(f"  孤兒: ...(另有 {len(orphans) - 20} 個未列出)")
    if problems:
        print(f"FAIL: 共 {len(problems)} 項問題")
        for p in problems:
            print(f"  {p}")
        return 1
    print("PASS: 全部檢查通過")
    return 0


if __name__ == "__main__":
    sys.exit(main())
