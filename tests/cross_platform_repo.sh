#!/bin/sh
set -eu

[ "$#" -eq 3 ] || { echo 'usage: cross_platform_repo.sh create|verify FIXTURE BINARY_DIR' >&2; exit 2; }
mode=$1 fixture=$2 binary_dir=$3
wrapper=$binary_dir/bed-rust
cli=$binary_dir/bedit-rust
fail() { echo "[repo-compat][FAIL] $*" >&2; exit 1; }

case $mode in
  create)
    [ ! -e "$fixture" ] || fail 'create fixture already exists'
    ed_binary=$(PATH=/usr/bin:/bin command -v ed 2>/dev/null || true)
    if [ -z "$ed_binary" ] || [ ! -x "$ed_binary" ]; then
      fail 'ed is required'
    fi
    if LC_ALL=C grep -a -m 1 'Bedit transparent editor shim' "$ed_binary" >/dev/null 2>&1; then
      fail "resolved ed is a Bedit shim: $ed_binary"
    fi
    echo "[repo-compat] resolved real ed: $ed_binary"
    mkdir -p "$fixture/work" "$fixture/store" "$fixture/home"
    printf 'before transfer\n' >"$fixture/work/portable.txt"
    printf '1c\nafter transfer\n.\nw\nq\n' |
      HOME="$fixture/home" BEDIT_HOME="$fixture/store" BEDIT_EDITOR="$ed_binary" \
      "$wrapper" "$fixture/work/portable.txt" >/dev/null
    ;;
  verify) ;;
  *) fail 'invalid mode' ;;
esac

access=$(find "$fixture/store/access" -type f -name '*::_::portable.txt::_::1::_::a')
[ -n "$access" ] || fail 'access record missing'
stored_path=$(awk -F '\t' 'NR == 1 { print $3 }' "$access")
editor=$(awk -F '\t' 'NR == 1 { print $4 }' "$access")
[ "$editor" = ed ] || fail "editor metadata is $editor"
listing=$(HOME="$fixture/home" BEDIT_HOME="$fixture/store" "$cli" -ls '*' '*' 2>&1) ||
  fail "listing command failed: $listing"
printf '%s\n' "$listing" | grep -F 'portable.txt' >/dev/null || fail 'listing cannot read transferred repository'
rendered=$(HOME="$fixture/home" BEDIT_HOME="$fixture/store" "$cli" -gbd "$stored_path" 1 2>&1) ||
  fail "render command failed: $rendered"
printf '%s\n' "$rendered" | grep -Fx 'after transfer' >/dev/null || fail 'rendered content mismatch'
diff=$(HOME="$fixture/home" BEDIT_HOME="$fixture/store" "$cli" -gd "$stored_path" 1 2>&1) ||
  fail "diff command failed: $diff"
printf '%s\n' "$diff" | grep -F '+after transfer' >/dev/null || fail 'diff body mismatch'
[ "$(find "$fixture/store/access" -type f | wc -l | tr -d ' ')" -eq 1 ] || fail 'access count'
[ "$(find "$fixture/store/backups" -type f | wc -l | tr -d ' ')" -eq 1 ] || fail 'backup count'
[ "$(find "$fixture/store/edits" -type f | wc -l | tr -d ' ')" -eq 1 ] || fail 'diff count'
echo "[repo-compat][PASS] mode=$mode"
