#!/usr/bin/env python3
"""Assemble the self-contained iOS webapp bundle from the web app source dir.
Read-only on the source dir; writes only into the destination dir.
Source/destination/icon dirs default to the local workspace layout and can
be overridden by env vars (used by CI, where the source is a fresh clone of
the public Zizi web repo and the icons live at that repo's root):
  ZIZI_SRC, ZIZI_DST, ZIZI_ICON_SRC
Excludes: *.bak*, the 12 obsolete packs (census 2026-12-17 section 5),
and PWA/Android/GitHub-only files (sw.js, manifest.webmanifest, .nojekyll,
.well-known/assetlinks.json). Adds the 3 icon files from the icon dir.
Patches ONLY the copied index.html: removes the <link rel=manifest> tag and
the v176 service-worker registration <script> block, and injects
ios-config.js (head) + ios-bridge.js (before </body>).
After copying, restore_assets.restore() decodes every base64 media pack in
the bundle into real files under assets/<pack>/ and rewrites each pack JSON
as a path index (report: ../restore-report.json), then
restore_assets.apply_patches() rewrites the copied JS/index.html
consumption points with an exact-string patch table (any count mismatch
aborts the build). Source files are never modified.
"""
import os, shutil, sys, hashlib, json
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import restore_assets
SRC = os.environ.get("ZIZI_SRC") or os.path.expanduser("~/workspace/github-pages-update")
ICON_SRC = os.environ.get("ZIZI_ICON_SRC") or os.path.expanduser("~/workspace/goals/children-s-traditional-chinese-learning-app/files/app-icon")
DST = os.environ.get("ZIZI_DST") or os.path.expanduser("~/workspace/goals/children-s-traditional-chinese-learning-app/ios/webapp")
OBSOLETE = {"diversity386a-img.json","diversity386b-img.json","diversity386t-img.json",
 "idioms385a-img.json","idioms385b-img.json","voice387-p2.json","voice390-p12.json",
 "voice390-p13.json","voice390-p14.json","voice390-p15.json","voice390-p16.json","voice390-sup.json"}
EXCLUDE = {"sw.js","manifest.webmanifest",".nojekyll"}
ICONS = ["icon-192.png","icon-512.png","icon-maskable-512.png"]
def main():
    if os.path.exists(DST):
        shutil.rmtree(DST)
    os.makedirs(DST)
    copied=[]
    for name in sorted(os.listdir(SRC)):
        p=os.path.join(SRC,name)
        if not os.path.isfile(p): continue
        if ".bak" in name or name in OBSOLETE or name in EXCLUDE: continue
        shutil.copy2(p, os.path.join(DST,name)); copied.append(name)
    for extra in sorted(os.listdir(os.path.join(os.path.dirname(DST),"webapp-src"))):
        shutil.copy2(os.path.join(os.path.dirname(DST),"webapp-src",extra), os.path.join(DST,extra)); copied.append(extra)
    for ic in ICONS:
        shutil.copy2(os.path.join(ICON_SRC,ic), os.path.join(DST,ic)); copied.append(ic)
    # patch copied index.html only
    ip=os.path.join(DST,"index.html"); s=open(ip,encoding="utf-8").read()
    assert '<link rel="manifest" href="manifest.webmanifest">' in s
    s=s.replace('<link rel="manifest" href="manifest.webmanifest">',"",1)
    start=s.find('<script>/* v176 ')
    assert start!=-1, "SW block start not found"
    end=s.find('</script>',start); assert end!=-1
    s=s[:start]+s[end+len('</script>'):]
    assert 'serviceWorker.register' not in s, "SW register still present"
    assert s.count("<head>")==1
    s=s.replace("<head>","<head>\n<script src=\"ios-config.js\"></script>",1)
    if "</body>" in s: s=s.replace("</body>","<script src=\"ios-bridge.js\"></script>\n</body>",1)
    else: s=s+"\n<script src=\"ios-bridge.js\"></script>\n"
    open(ip,"w",encoding="utf-8").write(s)
    # restore base64 media packs into real files, then patch the copies
    pre_total=sum(os.path.getsize(os.path.join(DST,n)) for n in copied)
    restore_assets.restore(DST, os.path.join(DST,"..","restore-report.json"))
    restore_assets.apply_patches(DST)
    print(f"pre-restore copiedBytes={pre_total}")
    total=0; manifest=[]
    for root,dirs,names in os.walk(DST):
        dirs.sort()
        for name in sorted(names):
            p=os.path.join(root,name); rel=os.path.relpath(p,DST); sz=os.path.getsize(p); total+=sz
            manifest.append({"file":rel,"bytes":sz,"sha256":hashlib.sha256(open(p,'rb').read()).hexdigest()})
    manifest.sort(key=lambda e:e["file"])
    json.dump({"source":"github-pages-update v187 staging","files":len(manifest),"totalBytes":total,"entries":manifest},
              open(os.path.join(DST,"..","webapp-manifest.json"),"w",encoding="utf-8"),ensure_ascii=False,indent=1)
    print(f"files={len(manifest)} totalBytes={total} totalMiB={total/1048576:.1f}")
if __name__=="__main__": main()
