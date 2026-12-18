#!/usr/bin/env python3
"""Restore base64 media packs in the assembled iOS webapp dir into real files.

For every media pack (flat {key: base64-or-data-URI} JSON, plus the nested
hair392-masks.json), each value is classified per entry (never per file:
art379-img.json mixes bare base64 and data URIs, and
unify371-old-hy-animation-img.json contains SVG entries), decoded, sniffed
by magic bytes, and written to assets/<pack-stem>/<index>.<ext> inside the
bundle. The pack JSON keeps its filename and becomes an index of the same
shape whose values are relative paths ("assets/<stem>/<index>.<ext>").
hair392-masks keeps its nested structure; only the media leaf "m" becomes a
path, other fields (orig, lum, ...) are preserved verbatim.
Non-media packs (sx.json, olx.json, and any pack with no media values) are
left untouched.

Also applies PATCHES: an exact-string patch table (file, old, new, expected
count) over the COPIED JS/index.html in the bundle, rewriting every census
(2026-12-17) consumption point that assumed a data URI / bare base64 value
so it accepts the restored relative path instead. Any count mismatch aborts
the build. Source files are never touched; only the bundle copies.

Usage: restore_assets.py <bundle-dir> [report-path] [--patch]
Report defaults to <bundle-dir>/../restore-report.json.
"""
import base64, binascii, json, os, sys

SKIP_NAMES = {"sx.json", "olx.json"}
B64_CHARS = set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")


def sniff_ext(raw, mime):
    if raw[:4] == b"RIFF" and raw[8:12] == b"WEBP":
        return "webp"
    if raw[:8] == b"\x89PNG\r\n\x1a\n":
        return "png"
    if raw[:3] == b"\xff\xd8\xff":
        return "jpg"
    if len(raw) >= 12 and raw[4:8] == b"ftyp":
        if raw[8:12] == b"M4A ":
            return "m4a"
        if mime == "audio/mp4":
            return "m4a"
        return "mp4"
    if mime == "image/svg+xml" or (raw[:1024].lstrip()[:1] == b"<" and b"<svg" in raw[:1024]):
        return "svg"
    return {"image/webp": "webp", "image/png": "png", "image/jpeg": "jpg",
            "audio/mp4": "m4a", "video/mp4": "mp4"}.get(mime)


def split_value(v):
    """Return (raw_bytes, ext) if v is a media base64/data-URI string, else None."""
    if not isinstance(v, str) or len(v) < 16:
        return None
    mime = None
    if v.startswith("data:"):
        comma = v.find(",")
        if comma < 0:
            return None
        header = v[5:comma]
        if ";base64" not in header:
            return None
        mime = header.split(";")[0] or None
        b64 = v[comma + 1:]
    else:
        if any(c not in B64_CHARS for c in v):
            return None
        b64 = v
    try:
        raw = base64.b64decode(b64, validate=True)
    except (binascii.Error, ValueError):
        return None
    ext = sniff_ext(raw, mime)
    if not ext:
        return None
    return raw, ext


def restore_pack_flat(dst, name, data):
    stem = name[:-5] if name.endswith(".json") else name
    out_dir = os.path.join(dst, "assets", stem)
    index = {}
    formats = {}
    total = 0
    for i, (k, v) in enumerate(data.items()):
        got = split_value(v)
        if got is None:
            raise AssertionError(f"{name}: entry {k!r} is not media but pack is mixed/media")
        raw, ext = got
        os.makedirs(out_dir, exist_ok=True)
        rel = f"assets/{stem}/{i}.{ext}"
        with open(os.path.join(dst, rel), "wb") as f:
            f.write(raw)
        index[k] = rel
        formats[ext] = formats.get(ext, 0) + 1
        total += len(raw)
    with open(os.path.join(dst, name), "w", encoding="utf-8") as f:
        json.dump(index, f, ensure_ascii=False, separators=(",", ":"))
    return {"kind": "flat", "entries": len(index), "decodedBytes": total, "formats": formats}


def restore_pack_nested(dst, name, data):
    stem = name[:-5] if name.endswith(".json") else name
    out_dir = os.path.join(dst, "assets", stem)
    formats = {}
    state = {"n": 0, "bytes": 0}

    def walk(node):
        if isinstance(node, dict):
            if "m" in node:
                got = split_value(node.get("m"))
                if got is not None:
                    raw, ext = got
                    os.makedirs(out_dir, exist_ok=True)
                    rel = f"assets/{stem}/{state['n']}.{ext}"
                    with open(os.path.join(dst, rel), "wb") as f:
                        f.write(raw)
                    node = dict(node)
                    node["m"] = rel
                    formats[ext] = formats.get(ext, 0) + 1
                    state["n"] += 1
                    state["bytes"] += len(raw)
                    return node
            return {k: walk(v) for k, v in node.items()}
        if isinstance(node, list):
            return [walk(v) for v in node]
        return node

    new_data = walk(data)
    if state["n"] == 0:
        return None
    with open(os.path.join(dst, name), "w", encoding="utf-8") as f:
        json.dump(new_data, f, ensure_ascii=False, separators=(",", ":"))
    return {"kind": "nested", "entries": state["n"], "decodedBytes": state["bytes"], "formats": formats}


def restore(dst, report_path=None):
    if report_path is None:
        report_path = os.path.join(os.path.dirname(os.path.abspath(dst)), "restore-report.json")
    report = {"packs": {}, "skipped": [], "totals": {"packsRestored": 0, "entries": 0, "decodedBytes": 0}}
    for name in sorted(os.listdir(dst)):
        if not name.endswith(".json"):
            continue
        path = os.path.join(dst, name)
        if not os.path.isfile(path):
            continue
        if name in SKIP_NAMES:
            report["skipped"].append({"file": name, "reason": "non-media (named skip)"})
            continue
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict) and data and all(isinstance(v, str) for v in data.values()):
            if all(isinstance(v, str) and v.startswith("assets/") for v in data.values()):
                report["skipped"].append({"file": name, "reason": "already restored"})
                continue
            probe = [split_value(v) for v in data.values()]
            if all(p is None for p in probe):
                report["skipped"].append({"file": name, "reason": "no media values"})
                continue
            info = restore_pack_flat(dst, name, data)
        elif isinstance(data, dict):
            info = restore_pack_nested(dst, name, data)
            if info is None:
                report["skipped"].append({"file": name, "reason": "no media leaves"})
                continue
        else:
            report["skipped"].append({"file": name, "reason": "non-media structure"})
            continue
        report["packs"][name] = info
        report["totals"]["packsRestored"] += 1
        report["totals"]["entries"] += info["entries"]
        report["totals"]["decodedBytes"] += info["decodedBytes"]
    with open(report_path, "w", encoding="utf-8") as f:
        json.dump(report, f, ensure_ascii=False, indent=1)
    print(f"restore: packs={report['totals']['packsRestored']} entries={report['totals']['entries']} "
          f"decodedBytes={report['totals']['decodedBytes']} skipped={len(report['skipped'])} report={report_path}")
    return report


# ---------------------------------------------------------------------------
# Exact-string patch table for the copied JS / index.html in the bundle.
# (file, old, new, expected_count, label)
# Validators become: assets/ path -> as-is; data URI -> as-is (compat for
# unrestored values); anything else -> '' / null. Splice sites use the value
# (now a relative path) directly as the src.
# ---------------------------------------------------------------------------
PATCHES = [
    # --- splice-type helpers: return the path directly ---
    ("art377.js",
     "return v.indexOf('data:')===0?v:'data:image/webp;base64,'+v;",
     "return (v.indexOf('data:')===0||v.indexOf('assets/')===0)?v:null;",
     1, "art377 src()"),
    ("art378.js",
     "return v.indexOf('data:')===0?v:'data:image/webp;base64,'+v}",
     "return (v.indexOf('data:')===0||v.indexOf('assets/')===0)?v:null}",
     1, "art378 src()"),
    ("fix372.js",
     "im.src=v.indexOf('data:')===0?v:'data:image/webp;base64,'+v;",
     "im.src=(v.indexOf('data:')===0||v.indexOf('assets/')===0)?v:'';",
     1, "fix372 idiom img src"),
    # --- validator-type srcOf (art379 / art380c, identical bodies) ---
    ("art379.js",
     "return /^[A-Za-z0-9+/=]+$/.test(u)?'data:image/webp;base64,'+u:null}",
     "return u.indexOf('assets/')===0?u:null}",
     1, "art379 srcOf()"),
    ("art380c.js",
     "return /^[A-Za-z0-9+/=]+$/.test(u)?'data:image/webp;base64,'+u:null}",
     "return u.indexOf('assets/')===0?u:null}",
     1, "art380c srcOf()"),
    # --- data-URI-only validators: also accept assets/ paths ---
    ("avatar297.js",
     "return (typeof u==='string'&&/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u))?u:null;",
     "return (typeof u==='string'&&(/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u)||u.indexOf('assets/')===0))?u:null;",
     1, "avatar297 boyImg()"),
    ("diversity386.js",
     "if(typeof u==='string'&&/^data:image\\/(webp|png|jpeg);base64,/.test(u))return u}",
     "if(typeof u==='string'&&(/^data:image\\/(webp|png|jpeg);base64,/.test(u)||u.indexOf('assets/')===0))return u}",
     1, "diversity386 imgOf()"),
    ("entry368.js",
     "return (typeof u==='string'&&/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(u))?u:''}",
     "return (typeof u==='string'&&(/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(u)||u.indexOf('assets/')===0))?u:''}",
     1, "entry368 img()"),
    ("idiom304.js",
     "return (typeof u==='string'&&/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u))?u:null}",
     "return (typeof u==='string'&&(/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u)||u.indexOf('assets/')===0))?u:null}",
     1, "idiom304 imgUrl()"),
    ("sports371.js",
     "return (typeof u==='string'&&/^data:image\\/(webp|png|jpeg);base64,/.test(u))?u:''}",
     "return (typeof u==='string'&&(/^data:image\\/(webp|png|jpeg);base64,/.test(u)||u.indexOf('assets/')===0))?u:''}",
     1, "sports371 imgOf()"),
    ("unify371.js",
     "return (typeof u==='string'&&/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(u))?u:''}",
     "return (typeof u==='string'&&(/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(u)||u.indexOf('assets/')===0))?u:''}",
     1, "unify371 imgUrl()"),
    ("why373.js",
     "return (b&&b.d&&typeof b.d[id]==='string'&&/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(b.d[id]))?b.d[id]:''}",
     "return (b&&b.d&&typeof b.d[id]==='string'&&(/^data:image\\/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$/.test(b.d[id])||b.d[id].indexOf('assets/')===0))?b.d[id]:''}",
     1, "why373 imgOf()"),
    # --- urlOf validators: bare-base64 branch becomes the assets/ branch ---
    ("img371.js",
     "if(t.how!=='SVG/CSS'&&/^[A-Za-z0-9+/=]{100,}$/.test(u))return 'data:image/webp;base64,'+u;",
     "if(t.how!=='SVG/CSS'&&u.indexOf('assets/')===0)return u;",
     1, "img371 urlOf()"),
    ("print373.js",
     "if(/^[A-Za-z0-9+/=]{100,}$/.test(v))return 'data:image/webp;base64,'+v;",
     "if(v.indexOf('assets/')===0)return v;",
     1, "print373 urlOf()"),
    ("rpg374.js",
     "if(/^[A-Za-z0-9+/=]{100,}$/.test(v))return 'data:image/webp;base64,'+v;return ''}",
     "if(v.indexOf('assets/')===0)return v;return ''}",
     1, "rpg374 urlOf()"),
    ("print308.js",
     "if(/^[A-Za-z0-9+/=]{100,}$/.test(v))return 'data:image/webp;base64,'+v;",
     "if(v.indexOf('assets/')===0)return v;",
     1, "print308 p373Url()"),
    # --- print308 bare-base64 validators / comic render ---
    ("print308.js",
     "function p314Src(c){var u=P314B&&P314B[c];\n return (typeof u==='string'&&/^[A-Za-z0-9+/=]+$/.test(u))?'data:image/webp;base64,'+u:null}",
     "function p314Src(c){var u=P314B&&P314B[c];\n return (typeof u==='string'&&(u.indexOf('assets/')===0||u.indexOf('data:')===0))?u:null}",
     1, "print308 p314Src()"),
    ("print308.js",
     "function b326src(b,k){var u=b&&b[k];return (typeof u==='string'&&/^[A-Za-z0-9+/=]+$/.test(u))?'data:image/webp;base64,'+u:null}",
     "function b326src(b,k){var u=b&&b[k];return (typeof u==='string'&&(u.indexOf('assets/')===0||u.indexOf('data:')===0))?u:null}",
     1, "print308 b326src()"),
    ("print308.js",
     "if(typeof u!=='string'||!/^[A-Za-z0-9+/=]+$/.test(u)){box.style.display='none';box.innerHTML='';return}",
     "if(typeof u!=='string'||!(u.indexOf('assets/')===0||u.indexOf('data:')===0)){box.style.display='none';box.innerHTML='';return}",
     1, "print308 comic value check"),
    ("print308.js",
     "box.innerHTML='<img src=\"data:image/webp;base64,'+u+'\" alt=\"\" draggable=\"false\" '",
     "box.innerHTML='<img src=\"'+u+'\" alt=\"\" draggable=\"false\" '",
     1, "print308 comic img src"),
    # --- direct splice sites: value is already a usable path ---
    ("fables391.js",
     "s.innerHTML='<img src=\"data:image/webp;base64,'+B[f]+'\" alt=\"'",
     "s.innerHTML='<img src=\"'+B[f]+'\" alt=\"'",
     1, "fables391 swap img"),
    ("fables391.js",
     "\"><img src=\"data:image/webp;base64,'+B[f.id]+'\" alt=\"'",
     "\"><img src=\"'+B[f.id]+'\" alt=\"'",
     1, "fables391 media() img"),
    ("feat363.js",
     "im.src='data:image/webp;base64,'+B365[slug];",
     "im.src=B365[slug];",
     1, "feat363 img365()"),
    ("feat363.js",
     "if(f&&B365[f]&&e.src.indexOf(B365[f].slice(0,64))<0)e.src='data:image/webp;base64,'+B365[f];",
     "if(f&&B365[f]&&e.src.indexOf(B365[f].slice(0,64))<0)e.src=B365[f];",
     1, "feat363 idiom swap"),
    ("feat363.js",
     "return '<img class=\"idiomimg\" src=\"data:image/webp;base64,'+B365[f]+'\" alt=\"'+esc(name)+'\">';",
     "return '<img class=\"idiomimg\" src=\"'+B365[f]+'\" alt=\"'+esc(name)+'\">';",
     1, "feat363 idiomPic html"),
    ("idioms385.js",
     "im.src='data:image/webp;base64,'+B[f];",
     "im.src=B[f];",
     1, "idioms385 swap img"),
    ("idioms385.js",
     "return '<img class=\"idiomimg\" src=\"data:image/webp;base64,'+B[f]+'\" alt=\"'+esc(name)+'\">';",
     "return '<img class=\"idiomimg\" src=\"'+B[f]+'\" alt=\"'+esc(name)+'\">';",
     1, "idioms385 idiomPic html"),
    # --- audio splice: voice376 (only audio splice in the app) ---
    ("voice376.js",
     "srcReady('data:audio/mp4;base64,'+b64,null);",
     "srcReady(b64,null);",
     1, "voice376 clip src"),
    # --- video: idiom310 Blob decode becomes a direct path src ---
    ("idiom310.js",
     "if(typeof u!=='string'||u.indexOf('data:video/mp4;base64,')!==0)throw new Error('bad');",
     "if(typeof u!=='string'||!(u.indexOf('assets/')===0||u.indexOf('data:video/mp4;base64,')===0))throw new Error('bad');",
     1, "idiom310 video value check"),
    ("idiom310.js",
     "     var b64=u.slice(22); u=null; if(j)j.v=null; j=null;\n"
     "     if(!/^[A-Za-z0-9+/=]+$/.test(b64))throw new Error('bad');\n"
     "     var pad=b64.slice(-2)==='=='?2:(b64.slice(-1)==='='?1:0);\n"
     "     var bytes=new Uint8Array(b64.length/4*3-pad),o=0,CH=65536;\n"
     "     for(var i=0;i<b64.length;i+=CH){\n"
     "      var bin=atob(b64.slice(i,i+CH));\n"
     "      for(var k=0;k<bin.length;k++)bytes[o++]=bin.charCodeAt(k);\n"
     "     }\n"
     "     b64=null;\n"
     "     VID=URL.createObjectURL(new Blob([bytes],{type:'video/mp4'}));\n"
     "     bytes=null;LOAD=2;if(S.on)mountVideo()})",
     "     VID=u;LOAD=2;if(S.on)mountVideo()})",
     1, "idiom310 Blob decode -> direct path"),
    # --- hair392: mask validation + placeholder/length checks on img src ---
    ("hair392.js",
     "if(!v||typeof v.m!=='string'||!/^data:image\\/(webp|png);base64,[A-Za-z0-9+/=]+$/.test(v.m)) return null;",
     "if(!v||typeof v.m!=='string'||!(/^data:image\\/(webp|png);base64,[A-Za-z0-9+/=]+$/.test(v.m)||v.m.indexOf('assets/')===0)) return null;",
     1, "hair392 maskOf() validation"),
    ("hair392.js",
     "if(src.length<1000||src.indexOf('data:image/gif')===0) return;",
     "if((src.length<1000&&src.indexOf('assets/')!==0)||src.indexOf('data:image/gif')===0) return;",
     1, "hair392 apply() placeholder check"),
    ("hair392.js",
     "(x.getAttribute('src')||'').length>=1000",
     "((x.getAttribute('src')||'').length>=1000||(x.getAttribute('src')||'').indexOf('assets/')===0)",
     1, "hair392 bulk swap length check"),
    ("hair392.js",
     "key+'|'+src.length",
     "key+'|'+src",
     2, "hair392 pending key uses src, not its length"),
    # --- index.html inline consumption points ---
    ("index.html",
     "function ceImgHtml(b,i,cls){return '<img class=\"'+(cls||'ceimg')+'\" src=\"data:image/webp;base64,'+CEB[b][i]+'\" alt=\"\">'}",
     "function ceImgHtml(b,i,cls){return '<img class=\"'+(cls||'ceimg')+'\" src=\"'+CEB[b][i]+'\" alt=\"\">'}",
     1, "index ceImgHtml()"),
    ("index.html",
     "(typeof u==='string'&&/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u))?'<img class=\"bodyimg295\"",
     "(typeof u==='string'&&(/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u)||u.indexOf('assets/')===0))?'<img class=\"bodyimg295\"",
     1, "index bodyImgHtml295()"),
    ("index.html",
     "function jobImgHtml(f,name){return '<img class=\"jobimg\" src=\"data:image/webp;base64,'+JOBB[f]+'\" alt=\"'+name+'\">'}",
     "function jobImgHtml(f,name){return '<img class=\"jobimg\" src=\"'+JOBB[f]+'\" alt=\"'+name+'\">'}",
     1, "index jobImgHtml()"),
    ("index.html",
     "src=\"data:image/webp;base64,'+TOPB[f]+'\"",
     "src=\"'+TOPB[f]+'\"",
     1, "index topImgHtml()"),
    ("index.html",
     "src=\"data:image/webp;base64,'+IDB[f]+'\"",
     "src=\"'+IDB[f]+'\"",
     1, "index idiomPic()"),
    ("index.html",
     "im.src='data:image/webp;base64,'+IDB[f];",
     "im.src=IDB[f];",
     1, "index idiomSwap()"),
    ("index.html",
     "src=\"data:image/webp;base64,'+TILEB[f]+'\"",
     "src=\"'+TILEB[f]+'\"",
     1, "index tileImgHtml()"),
    ("index.html",
     "src=\"data:image/webp;base64,'+INB[f]+'\"",
     "src=\"'+INB[f]+'\"",
     1, "index inImgHtml()"),
    ("index.html",
     "return (typeof u==='string'&&/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u))?u:null;",
     "return (typeof u==='string'&&(/^data:image\\/webp;base64,[A-Za-z0-9+/=]+$/.test(u)||u.indexOf('assets/')===0))?u:null;",
     1, "index avImg295()"),
]


def apply_patches(dst):
    applied = 0
    for fname, old, new, expected, label in PATCHES:
        path = os.path.join(dst, fname)
        with open(path, encoding="utf-8") as f:
            text = f.read()
        count = text.count(old)
        if count != expected:
            raise AssertionError(
                f"patch failed [{label}] file={fname} expected={expected} found={count} old={old[:120]!r}")
        text = text.replace(old, new)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        applied += 1
    print(f"patches: {applied}/{len(PATCHES)} applied")
    return applied


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    dst = args[0]
    report = args[1] if len(args) > 1 else None
    restore(dst, report)
    if "--patch" in sys.argv:
        apply_patches(dst)


if __name__ == "__main__":
    main()
