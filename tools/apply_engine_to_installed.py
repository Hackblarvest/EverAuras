"""Apply the ForeverEngineAura integration to the INSTALLED (already renamed) EverAuras copy,
without a full rebuild. Idempotent. Mirrors install_engine_aura() in forever_patches.py exactly,
via the shared hunks in engine_hunks.py, but with EverAuras names.

Only for a copy of the version these tools belong to. Everything is checked first (every hunk finds its place or is
there already, every marker, the syntax) and written only when all of it is right: a copy of another version, where the
hunks do not fit, stays as it was instead of ending as a mix of two.

Usage: EVERAURAS_ADDONS="<path to Interface/AddOns>" python apply_engine_to_installed.py
       EVERAURAS_ADDONS names the folder with the installed copy, as for rebuild_everauras.sh: there is no default
"""
import io, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from engine_hunks import BUFFTRIGGER2_HUNKS, PROTOTYPES_HUNKS, OPTIONS_HUNKS, CORE_HUNKS, TOC_HUNKS, NEW_FILES, CHECKS, rename

ADDONS = os.environ.get("EVERAURAS_ADDONS") or ""
FILES_SRC = os.path.join(HERE, "forever_files")


def read(p):
    return io.open(p, encoding="utf-8", errors="surrogateescape").read()


def write(p, s):
    io.open(p, "w", encoding="utf-8", errors="surrogateescape", newline="").write(s)


def installed(rel):
    return os.path.join(ADDONS, rename(rel))


def stop(why):
    print("  !! " + why)
    sys.exit("Nothing was changed. These tools fit only an installed copy of their own version: "
             "build and install this one with tools/rebuild_everauras.sh.")


def read_installed(rel):
    if not os.path.exists(installed(rel)):
        stop(f"{rename(rel)} is not there in {ADDONS}")
    return read(installed(rel))


def apply_hunks(s, hunks, label):
    applied = skipped = 0
    for old, new in hunks:
        old, new = rename(old), rename(new)
        if new in s:
            skipped += 1
            continue
        n = s.count(old)
        if n != 1:
            stop(f"{label}: anchor count {n} (expected 1): {old.strip()[:70]!r}")
        s = s.replace(old, new, 1)
        applied += 1
    print(f"  {label}: {applied} to apply, {skipped} already present")
    return s


def main():
    if not os.path.isdir(ADDONS):
        sys.exit("EVERAURAS_ADDONS must name the Interface/AddOns folder with the installed copy (there is no default)")
    texts = {rel: rename(read(os.path.join(FILES_SRC, src_name))) for src_name, rel in NEW_FILES}   # each file as it is to be
    for rel, hunks in [("M33kAuras/BuffTrigger2.lua", BUFFTRIGGER2_HUNKS), ("M33kAuras/Prototypes.lua", PROTOTYPES_HUNKS)] \
            + list(OPTIONS_HUNKS.items()) + list(CORE_HUNKS.items()) + [(rel, [(old, to)]) for rel, old, to in TOC_HUNKS]:
        texts[rel] = apply_hunks(texts[rel] if rel in texts else read_installed(rel), hunks, rename(rel))

    for rel, markers in CHECKS.items():
        s = texts[rel] if rel in texts else read_installed(rel)
        for m in markers:
            if rename(m) not in s:
                stop(f"marker missing in {rename(rel)}: {m.strip()}")

    # syntax check of every Lua file the hunks touch or add, so a newly patched file is never left out
    try:
        from luaparser import ast
    except ImportError:
        ast = None
        print("  (luaparser not available - syntax not verified)")
    for rel in sorted(r for r in texts if ast and r.endswith(".lua")):
        try:
            ast.parse(texts[rel].encode("utf-8", "surrogateescape").decode("utf-8", "replace"))
            print(f"  syntax OK: {rename(rel)}")
        except Exception as e:
            print(f"  !! SYNTAX ERROR in {rename(rel)}: {e}")
            sys.exit("Nothing was changed.")

    for rel, text in texts.items():
        write(installed(rel), text)
    print(f"engine-aura applied to installed copy: {len(texts)} files in {ADDONS}")


if __name__ == "__main__":
    main()
