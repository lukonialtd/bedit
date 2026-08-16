#!/usr/bin/env bash
set -euo pipefail

repo="${1:-.}"
repo="$(realpath "$repo")"

git -C "$repo" rev-parse --is-inside-work-tree >/dev/null

name="$(basename "$repo")"
sha="$(git -C "$repo" rev-parse --short=12 HEAD)"
stamp="$(date -u +%Y%m%d-%H%M%SZ)"
out="${2:-$PWD/${name}-review-${stamp}-${sha}.tar.gz}"

if [ -n "$(git -C "$repo" status --porcelain)" ]; then
    echo "ERROR: worktree is not clean."
    echo "Commit/stash changes first so the review tar exactly matches HEAD."
    git -C "$repo" status --short
    exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

root="$tmp/${name}"
mkdir -p "$root"

git -C "$repo" archive HEAD | tar -x -C "$root"

{
    echo "Repository: $name"
    echo "Commit: $(git -C "$repo" rev-parse HEAD)"
    echo "Branch: $(git -C "$repo" branch --show-current)"
    echo "Created UTC: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    echo
    echo "Recent commits:"
    git -C "$repo" log --oneline -20
} > "$root/ARCHITECT_REVIEW_METADATA.txt"

tar -C "$tmp" -czf "$out" "$name"

echo
echo "Created:"
ls -lh "$out"
echo
echo "SHA256:"
sha256sum "$out"


