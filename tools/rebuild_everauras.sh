#!/usr/bin/env bash
# Rebuilds EverAuras - our World of Warcraft: Forever fork of M33kAuras / WeakAuras - and installs it.
#
#   libs    = an upstream GitHub release zip (packager output, has all externals)
#   source  = upstream main branch (where the Forever fixes land)
#   patches = our Forever fixes + the engine-driven aura system
#             (tools/forever_patches.py, tools/engine_hunks.py, tools/forever_files/)
#   brand   = our rename to EverAuras (tools/rename_to_everauras.py)
#   addons  = our companion addons (addons/*), installed alongside
#
# Upstream: m33shoq/M33kAuras, itself a fork of WeakAuras/WeakAuras2 (GPL-2.0).
# Our changes live in this repository, never in the vendored source, so upstream fixes can
# be pulled at any time: name a newer commit (below) and run this script again. A patch that no
# longer finds its place upstream is printed ("!! anchor not found"); the build stops before
# installing anything when a key part of the engine is not there afterwards (CHECKS in
# tools/engine_hunks.py).
#
# Usage (Git Bash):   EVERAURAS_ADDONS="<path to Interface/AddOns>" bash tools/rebuild_everauras.sh
#   EVERAURAS_ADDONS=<path to Interface/AddOns>   the folder to install into: always named, there is no default
#   EVERAURAS_WORKDIR=<dir>                        build directory (default: m33k-build; wiped on every run)
#   EVERAURAS_UPSTREAM=<commit|tag|branch>         pins the upstream source (default: latest main).
#                                                  A file tools/UPSTREAM with the same content does the
#                                                  same without the variable - commit it to freeze a
#                                                  known-good upstream for everyone building the repo.
#   EVERAURAS_UPSTREAM_RELEASE=<release tag>       pins the release the libraries come from (default:
#                                                  the latest release). tools/UPSTREAM_RELEASE does the
#                                                  same; together the two files make a build reproducible.
set -euo pipefail

REPO="m33shoq/M33kAuras"
# the only place in tools/ with the number: the code and every TOC of the build get it from here
VERSION="1.4.0"
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$TOOLS/.." && pwd)"
W="${EVERAURAS_WORKDIR:-$ROOT/m33k-build}"
ADDONS="${EVERAURAS_ADDONS:-}"
if [ -z "$ADDONS" ] || [ ! -d "$ADDONS" ]; then
  echo "!! EVERAURAS_ADDONS must name the Interface/AddOns folder to install into (an existing folder; there is no default)"; exit 1
fi
ADDONS="$(cd "$ADDONS" && pwd)"
UPSTREAM_DIRS="M33Auras M33kAuras M33kAurasArchive M33kAurasModelPaths M33kAurasOptions M33kAurasTemplates WeakAuras"

rm -rf "$W"; mkdir -p "$W"; cd "$W"

UPSTREAM_RELEASE="${EVERAURAS_UPSTREAM_RELEASE:-}"
if [ -z "$UPSTREAM_RELEASE" ] && [ -f "$TOOLS/UPSTREAM_RELEASE" ]; then
  UPSTREAM_RELEASE="$(tr -d '[:space:]' < "$TOOLS/UPSTREAM_RELEASE")"
fi
echo "== upstream release (for the bundled libraries): ${UPSTREAM_RELEASE:-latest}"
if [ -n "$UPSTREAM_RELEASE" ]; then release_api="repos/$REPO/releases/tags/$UPSTREAM_RELEASE"
else release_api="repos/$REPO/releases/latest"; fi
url=$(gh api "$release_api" --jq '.assets[] | select(.name | endswith(".zip")) | .browser_download_url' | head -1)
[ -n "$url" ] || { echo "no release zip for ${UPSTREAM_RELEASE:-latest}"; exit 1; }
echo "   $url"
curl -sL --max-time 600 -o release.zip "$url"
mkdir release && (cd release && unzip -q ../release.zip)

UPSTREAM_REF="${EVERAURAS_UPSTREAM:-}"
if [ -z "$UPSTREAM_REF" ] && [ -f "$TOOLS/UPSTREAM" ]; then
  UPSTREAM_REF="$(tr -d '[:space:]' < "$TOOLS/UPSTREAM")"
fi
echo "== upstream source (for the Forever fixes): ${UPSTREAM_REF:-latest main}"
if [ -z "$UPSTREAM_REF" ]; then
  git clone -q --depth 1 --branch main "https://github.com/$REPO.git" src
else
  # a shallow fetch of exactly the pinned ref, whether it is a commit, a tag or a branch.
  # A commit must be fetched by its FULL sha (git refuses abbreviated ones); expand it via the API.
  if [[ "$UPSTREAM_REF" =~ ^[0-9a-f]{4,39}$ ]]; then
    UPSTREAM_REF="$(gh api "repos/$REPO/commits/$UPSTREAM_REF" --jq .sha)"
  fi
  git init -q src && git -C src remote add origin "https://github.com/$REPO.git"
  git -C src fetch -q --depth 1 origin "$UPSTREAM_REF"
  git -C src checkout -q FETCH_HEAD
fi
upstream="$(git -C src rev-parse --short HEAD)"
echo "   $upstream  ($(git -C src log -1 --format='%ci %s'))"

echo "== overlay source over the release libraries"
for d in $UPSTREAM_DIRS; do
  [ -d "src/$d" ] || continue
  (cd "src/$d" && find . -type f ! -path '*/Libs/*' | while read -r f; do
     mkdir -p "$W/release/$d/$(dirname "$f")"; cp "$f" "$W/release/$d/$f"; done)
done

echo "== interface version + packager tokens"
today=$(date +%Y-%m-%d)
# Forever's own: 1.60.1 and 1.60.2.
for t in release/*/*.toc; do
  for v in 16001 16002; do
    grep -q "^## Interface:.*$v" "$t" || sed -i -E "s/^(## Interface: [0-9, ]+)\$/\1, $v/" "$t"
  done
done
grep -rlE '@project-version@|@build-time@|@project-date-iso@|@project-abbreviated-hash@' release \
  --include=*.lua --include=*.xml --include=*.toc | while read -r f; do
  sed -i -E "s/@project-version@/$VERSION+$upstream/g; s/@build-time@/$today/g; s/@project-date-iso@/$today/g; s/@project-abbreviated-hash@/$upstream/g" "$f"
done
# Init.lua compares the TOC version against the literal token to detect an unpackaged build.
sed -i "s/if versionStringFromToc == \"$VERSION+$upstream\" then/if versionStringFromToc == \"@project-version@\" then/" release/M33kAuras/Init.lua

echo "== packager filters (@debug@/@alpha@ off, @non-debug@ on, @do-not-package@ dropped)"
python "$TOOLS/packager_filters.py" $(for d in $UPSTREAM_DIRS; do [ -d "release/$d" ] && printf 'release/%s ' "$d"; done)

echo "== Forever fixes (IsRetail routing, spec IDs, secrets, engine-driven auras)"
python "$TOOLS/forever_patches.py" release

echo "== rebrand to EverAuras"
python "$TOOLS/rename_to_everauras.py" release "$upstream" "$VERSION"

echo "== drop the settings-migration stubs (nothing to migrate from on Forever; the names belong to other addons)"
rm -rf release/M33Auras release/WeakAuras

echo "== drop upstream's repository files from the addon folders (its changelog would read as ours)"
rm -f release/*/CHANGELOG.md release/*/cspell.json release/*/stylua.toml

echo "== install"
# our own settings-migration stubs from 0.2-0.4 builds; other addons use the same folder names,
# so remove them only when the TOC says they are ours. Nothing else is ever deleted.
for d in M33Auras WeakAuras; do
  if grep -qs "EverAuras Settings Migration" "$ADDONS/$d/$d.toc"; then rm -rf "$ADDONS/$d"; fi
done
for d in release/*/; do n=$(basename "$d"); rm -rf "$ADDONS/$n"; cp -r "$d" "$ADDONS/$n"; done
for d in "$ROOT"/addons/*/; do n=$(basename "$d"); rm -rf "$ADDONS/$n"; cp -r "$d" "$ADDONS/$n"; done
echo "installed EverAuras $VERSION+$upstream -> $ADDONS"
ls "$ADDONS" | grep -E 'EverAuras|Forever|M33|WeakAuras'
