#!/usr/bin/env bash
# Build FloatDict.koplugin.zip from a committed tree.
#
# The archive is an allowlist, not "everything in the folder": only the files
# KOReader needs at runtime. The docs, the tests, the tools and the CI files
# stay out. The script checks the exact contents of the archive and the Lua
# syntax before printing the sha256 that goes with the release.
#
# The asset name is fixed (FloatDict.koplugin.zip): it is the name the
# in-app updater looks for first.
#
#   tools/release-zip.sh            HEAD
#   tools/release-zip.sh v6.2.6     a branch, tag or commit
#
# Output goes to $FLOATDICT_RELEASE_DIR (default: /tmp).
set -euo pipefail

case "${1:-}" in
    -h|--help)
        echo "usage: $0 [ref]"
        echo "builds FloatDict.koplugin.zip from a commit (default HEAD)"
        exit 0
        ;;
esac

ref="${1:-HEAD}"

cd "$(git rev-parse --show-toplevel)"

if ! git rev-parse --verify --quiet "${ref}^{commit}" >/dev/null; then
    echo "error: not a commit: $ref" >&2
    exit 1
fi

# a release is a commit: never package a half-finished working tree
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    echo "error: the working tree has uncommitted changes; commit them first" >&2
    exit 1
fi

version=$(git show "${ref}:_meta.lua" \
    | sed -n 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"\([^"]*\)".*$/\1/p' \
    | head -n 1)
if [ -z "$version" ]; then
    echo "error: no version in ${ref}:_meta.lua" >&2
    exit 1
fi

# the complete allowlist: anything else, even a new module at the root,
# has to be added here on purpose (keep in sync with _isRuntimeFile in updater.lua)
mapfile -t files < <(
    git ls-tree -r --name-only "$ref" | awk '
        $0 == "LICENSE" || $0 == "_meta.lua" || $0 == "main.lua" \
            || $0 == "dictzip.lua" || $0 == "engine.lua" \
            || $0 == "stardict.lua" || $0 == "wordreview.lua" \
            || $0 == "updater.lua" || $0 == "l10n.lua" \
            || $0 == "about.lua" { print; next }
        /^modules\/[^\/]+\.lua$/ { print; next }
        /^l10n\/[^\/]+\.po$/ { print; next }
        /^floatingdictionary-images\/[^\/]+\.svg$/ { print; next }
    ' | LC_ALL=C sort
)

for required in _meta.lua main.lua dictzip.lua engine.lua stardict.lua \
        wordreview.lua updater.lua l10n.lua about.lua l10n/en.po; do
    found=0
    for file in "${files[@]}"; do
        if [ "$file" = "$required" ]; then
            found=1
            break
        fi
    done
    if [ "$found" -eq 0 ]; then
        echo "error: ${required} is missing from the allowlist" >&2
        exit 1
    fi
done

for tool in unzip luac5.1; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool is needed to check the archive" >&2
        exit 1
    fi
done

out_dir="${FLOATDICT_RELEASE_DIR:-/tmp}"
out="$out_dir/FloatDict.koplugin.zip"
mkdir -p "$out_dir"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
archive="$tmp/release.zip"

git archive --format=zip --prefix=FloatDict.koplugin/ "$ref" \
    -o "$archive" -- "${files[@]}"

# exact contents: no directory entries, no extra file, no docs, no tests
mapfile -t actual < <(
    unzip -Z1 "$archive" \
        | grep -v '/$' \
        | sed -n 's#^FloatDict\.koplugin/##p' \
        | LC_ALL=C sort
)
if [ "${#actual[@]}" -ne "${#files[@]}" ]; then
    echo "error: the archive has ${#actual[@]} files, the allowlist has ${#files[@]}" >&2
    printf '  %s\n' "${actual[@]}" >&2
    exit 1
fi
for i in "${!files[@]}"; do
    if [ "${actual[$i]}" != "${files[$i]}" ]; then
        echo "error: the archive contents differ from the allowlist" >&2
        echo "  expected: ${files[$i]}" >&2
        echo "  in zip:   ${actual[$i]}" >&2
        exit 1
    fi
done

unzip -q "$archive" -d "$tmp/check"
while IFS= read -r -d '' file; do
    luac5.1 -p "$file"
done < <(find "$tmp/check" -type f -name '*.lua' -print0)

mv "$archive" "$out"

echo "version $version"
echo "wrote $out"
echo "files ${#files[@]}"
sha256sum "$out"
