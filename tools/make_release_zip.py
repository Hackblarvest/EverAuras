"""Zip a built EverAuras install into a release archive.

Usage: python tools/make_release_zip.py <AddOns dir> <version> [out.zip]

Packs the four EverAuras folders a player copies into Interface/AddOns. Left out on purpose:
EverAurasTemplates (upstream names its TOC M33AurasTemplates.toc, so the game never loaded it and
CurseForge rejects a folder whose TOC does not match its name; its templates are retail class
setups that were never checked on Forever), the settings-migration stubs upstream ships (M33Auras, WeakAuras - nothing to migrate from on Forever, and
the folder names belong to other addons; media paths of imported auras are rewritten instead, see
tools/forever_files/ForeverImport.lua), and the development addons in addons/ (!ForeverCompat,
ForeverDevInfo, !ForeverSVCanary) as well as the generated !ForeverSVBridge.
Stops when the folders hold another version than the one the archive is to be called.
"""
import os, re, sys, zipfile

FOLDERS = ["EverAuras", "EverAurasOptions", "EverAurasArchive", "EverAurasModelPaths"]
SKIP_SUFFIX = (".bak", ".orig", ".tmp")


def main():
    if len(sys.argv) < 3:
        print(__doc__); sys.exit(2)
    addons, version = sys.argv[1], sys.argv[2]
    out = sys.argv[3] if len(sys.argv) > 3 else f"EverAuras-{version}.zip"
    missing = [f for f in FOLDERS if not os.path.isdir(os.path.join(addons, f))]
    if missing:
        print("missing folders:", ", ".join(missing)); sys.exit(1)
    for f in FOLDERS:
        toc = open(os.path.join(addons, f, f + ".toc"), encoding="utf-8", errors="replace").read()
        built = re.search(r"^## Version: *([^\s+]*)", toc, re.M)
        if not built or built.group(1) != version:
            print(f"{f} is version {built and built.group(1)}, not {version}: raise VERSION in tools/rebuild_everauras.sh and build again")
            sys.exit(1)
    n = 0
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for folder in FOLDERS:
            root = os.path.join(addons, folder)
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames.sort()
                for fn in sorted(filenames):
                    if fn.endswith(SKIP_SUFFIX):
                        continue
                    full = os.path.join(dirpath, fn)
                    arc = os.path.relpath(full, addons).replace(os.sep, "/")
                    z.write(full, arc)
                    n += 1
    print(f"{out}: {n} files, {os.path.getsize(out) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
