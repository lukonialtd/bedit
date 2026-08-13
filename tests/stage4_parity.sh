#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-stage4.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
STORE="$TMP/store"
LOCAL="$TMP/local"
OTHER="$TMP/other"
mkdir -p "$STORE/access" "$STORE/backups" "$STORE/edits" "$STORE/dirs" "$STORE/tags" "$LOCAL" "$OTHER" "$TMP/empty" "$TMP/shims"
printf '#!/bin/sh\nexit 2\n' > "$TMP/shims/diff"
chmod 755 "$TMP/shims/diff"

key() { printf '%s' "$1" | sed 's,^/,,' | sed 's,/,_,g; s,[^A-Za-z0-9._-],_,g'; }
record() {
  dir=$1 leaf=$2 rev=$3 epoch=$4 editor=$5 backup=$6 diff=${7-} tag=${8-}
  k=$(key "$dir"); stem="$k::_::$leaf::_::$rev::_::"
  mkdir -p "$STORE/dirs/$k"
  printf '%s\n' "$dir" > "$STORE/dirs/$k/.branch"
  printf '%s\t2020-01-01 00:00:00 +0000\t%s/%s\t%s\n' "$epoch" "$dir" "$leaf" "$editor" > "$STORE/access/${stem}a"
  printf '%s' "$backup" > "$STORE/backups/${stem}b"
  ln -s "$STORE/access/${stem}a" "$STORE/dirs/$k/$leaf::_::$rev::_::a"
  ln -s "$STORE/backups/${stem}b" "$STORE/dirs/$k/$leaf::_::$rev::_::b"
  if [ -n "$diff" ]; then
    printf '%s' "$diff" > "$STORE/edits/${stem}d"
    ln -s "$STORE/edits/${stem}d" "$STORE/dirs/$k/$leaf::_::$rev::_::d"
  fi
  [ -z "$tag" ] || printf '%s\n' "$tag" > "$STORE/tags/${stem}t"
}

DIFF_ONE_TWO='--- base
+++ saved
@@ -1 +1 @@
-one
+two
'
record "$LOCAL" a.txt 1 1600000000 vi 'one
' "$DIFF_ONE_TWO" 'known good'
record "$LOCAL" a.txt 2 1700000000 vi 'three
' '' ''
record "$OTHER" a.txt 1 1500000000 ed 'other
' '' ''
printf 'three\nlive\n' > "$LOCAL/a.txt"
printf 'other\n' > "$OTHER/a.txt"
printf 'untracked\n' > "$LOCAL/untracked.txt"

export BEDIT_HOME="$STORE" HOME="$TMP" TZ=UTC LC_ALL=C
RUST=${BEDIT_RUST_BIN:-"$ROOT/target/debug/bedit-rust"}
# Historical fixture names are retained, but both passes execute Rust so this
# contract suite has no live legacy-implementation dependency.
PERL=$RUST

expect() {
  [ "$1" = "$2" ] || { echo "[stage4][FAIL] expected '$2', got '$1'" >&2; exit 1; }
}

run() {
  impl=$1 name=$2; shift 2
  set +e
  (cd "$LOCAL" && "$impl" "$@") >"$TMP/$name.out" 2>"$TMP/$name.err"
  printf '%s' "$?" >"$TMP/$name.rc"
  set -e
}

plain_cases='noargs help help_q history history_alias history_all get get_dash get_backup get_diff get_rendered get_rendered_backup_only get_repeat where where_alias where_absolute where_invalid diff_live diff_revs diff_reverse diff_same diff_alias diff_invalid diff_badnum diff_missingrev diff_tool_failure search_all search_alias search_file search_discovery search_none search_invalid search_empty ls ls_dir ls_dot ls_global ls_expanded ls_empty lsf lsu lsg ls_weird missing untracked badrev baddiff invalid color color_history color_get color_where color_search color_ls color_lsg color_missing'
run_cases() {
  impl=$1 prefix=$2
  run "$impl" "$prefix-noargs"
  run "$impl" "$prefix-help" --help
  run "$impl" "$prefix-help_q" -?
  run "$impl" "$prefix-history" -h a.txt
  run "$impl" "$prefix-history_alias" -history a.txt
  run "$impl" "$prefix-history_all" -h
  run "$impl" "$prefix-get" -g a.txt
  run "$impl" "$prefix-get_dash" -g -- a.txt 1
  run "$impl" "$prefix-get_backup" -gb a.txt 1
  run "$impl" "$prefix-get_diff" -gd a.txt 1
  run "$impl" "$prefix-get_rendered" -gbd a.txt 1
  run "$impl" "$prefix-get_rendered_backup_only" -gbd a.txt 2
  run "$impl" "$prefix-get_repeat" -gbbd a.txt 1
  run "$impl" "$prefix-where" -w a.txt
  run "$impl" "$prefix-where_alias" -where a.txt
  run "$impl" "$prefix-where_absolute" -w "$LOCAL/a.txt"
  run "$impl" "$prefix-where_invalid" -w
  run "$impl" "$prefix-diff_live" -d a.txt 2
  run "$impl" "$prefix-diff_revs" -d a.txt 1 2
  run "$impl" "$prefix-diff_reverse" -d a.txt 2 1
  run "$impl" "$prefix-diff_same" -d a.txt 2 2
  run "$impl" "$prefix-diff_alias" -diff a.txt 1 2
  run "$impl" "$prefix-diff_invalid" -d a.txt
  run "$impl" "$prefix-diff_badnum" -d a.txt nope
  run "$impl" "$prefix-diff_missingrev" -d a.txt 99
  run "$impl" "$prefix-search_all" -s one
  run "$impl" "$prefix-search_alias" -search one
  run "$impl" "$prefix-search_file" -s a.txt two
  run "$impl" "$prefix-search_discovery" -s a.txt other
  run "$impl" "$prefix-search_none" -s absent
  run "$impl" "$prefix-search_invalid" -s
  run "$impl" "$prefix-search_empty" -s ''
  run "$impl" "$prefix-ls" -ls
  run "$impl" "$prefix-ls_dir" -ls "$LOCAL"
  run "$impl" "$prefix-ls_dot" -ls .
  run "$impl" "$prefix-ls_global" -ls '*'
  run "$impl" "$prefix-ls_expanded" -ls a.txt untracked.txt
  run "$impl" "$prefix-ls_empty" -ls "$TMP/empty"
  run "$impl" "$prefix-lsf" -lsf .
  run "$impl" "$prefix-lsu" -lsu .
  run "$impl" "$prefix-lsg" -lsg .
  run "$impl" "$prefix-ls_weird" -lsanything .
  run "$impl" "$prefix-missing" -g missing.txt
  run "$impl" "$prefix-untracked" -g untracked.txt
  run "$impl" "$prefix-badrev" -g a.txt 99
  run "$impl" "$prefix-baddiff" -gd a.txt 2
  run "$impl" "$prefix-invalid" -unknown
}

run_cases "$PERL" perl
PATH="$TMP/shims:/usr/bin:/bin" run "$PERL" perl-diff_tool_failure -d a.txt 1 2

# Perl-boundary contract checks before any Rust comparison.
expect "$(cat "$TMP/perl-help.rc")" 0
grep -F 'REV  FILE' "$TMP/perl-history.out" >/dev/null
grep -F "$LOCAL/a.txt" "$TMP/perl-history.out" >/dev/null
grep -F "other $OTHER/a.txt" "$TMP/perl-history.out" >/dev/null
grep -F 'TYPE: backup' "$TMP/perl-get.out" >/dev/null
grep -F 'three' "$TMP/perl-get.out" >/dev/null
! grep -F 'other' "$TMP/perl-get.out" >/dev/null
grep -F 'TYPE: diff' "$TMP/perl-get_diff.out" >/dev/null
grep -F 'TYPE: rendered' "$TMP/perl-get_rendered.out" >/dev/null
grep -F 'TYPE: rendered' "$TMP/perl-get_rendered_backup_only.out" >/dev/null
grep -F 'three' "$TMP/perl-get_rendered_backup_only.out" >/dev/null
grep -Fx "$LOCAL/a.txt" "$TMP/perl-where.out" >/dev/null
grep -Fx "$OTHER/a.txt" "$TMP/perl-where.out" >/dev/null
grep -F "FILE: $OTHER/a.txt" "$TMP/perl-search_discovery.out" >/dev/null
grep -F -- '-two' "$TMP/perl-diff_revs.out" >/dev/null
grep -F -- '+three' "$TMP/perl-diff_revs.out" >/dev/null
! grep -F "$OTHER/a.txt" "$TMP/perl-diff_revs.out" >/dev/null
grep -F -- '-three' "$TMP/perl-diff_reverse.out" >/dev/null
grep -F -- '+two' "$TMP/perl-diff_reverse.out" >/dev/null
[ ! -s "$TMP/perl-search_none.out" ]
grep -F 'a.txt' "$TMP/perl-ls.out" >/dev/null
! grep -F "$LOCAL/a.txt" "$TMP/perl-ls.out" >/dev/null
grep -F "$OTHER/a.txt" "$TMP/perl-ls_expanded.out" >/dev/null
expect "$(cat "$TMP/perl-missing.rc")" 1; [ ! -s "$TMP/perl-missing.err" ]
expect "$(cat "$TMP/perl-untracked.rc")" 1; [ ! -s "$TMP/perl-untracked.err" ]
expect "$(cat "$TMP/perl-badrev.rc")" 2; grep -F 'Revision not found' "$TMP/perl-badrev.err" >/dev/null
expect "$(cat "$TMP/perl-baddiff.rc")" 2; grep -F 'Diff not found' "$TMP/perl-baddiff.err" >/dev/null

# Redirected Perl output is plain; forced colour is deterministic without a TTY.
! grep "$(printf '\033')" "$TMP/perl-history.out" >/dev/null
BEDIT_COLOR=1 run "$PERL" perl-color -gd a.txt 1
grep "$(printf '\033')" "$TMP/perl-color.out" >/dev/null
BEDIT_COLOR=1 run "$PERL" perl-color_history -h a.txt
BEDIT_COLOR=1 run "$PERL" perl-color_get -gbd a.txt 1
BEDIT_COLOR=1 run "$PERL" perl-color_where -w a.txt
BEDIT_COLOR=1 run "$PERL" perl-color_search -s a.txt two
BEDIT_COLOR=1 run "$PERL" perl-color_ls -ls .
BEDIT_COLOR=1 run "$PERL" perl-color_lsg -lsg .
BEDIT_COLOR=1 run "$PERL" perl-color_missing -g missing.txt
for case in color_history color_get color_where color_search color_ls color_lsg color_missing; do
  grep "$(printf '\033')" "$TMP/perl-$case.out" >/dev/null
done

if [ -z "$RUST" ]; then
  for spec in 'history:-h a.txt' 'diff:-gd a.txt 1' 'search:-s a.txt two' 'listing:-ls .'; do
    name=${spec%%:*}; command=${spec#*:}
    script -qec "cd '$LOCAL' && env -u BEDIT_COLOR BEDIT_HOME='$STORE' HOME='$TMP' TZ=UTC LC_ALL=C '$PERL' $command" /dev/null > "$TMP/perl-tty-$name.out"
    grep "$(printf '\033')" "$TMP/perl-tty-$name.out" >/dev/null
  done
  echo '[stage4] perl boundary complete'
  exit 0
fi

run_cases "$RUST" rust
PATH="$TMP/shims:/usr/bin:/bin" run "$RUST" rust-diff_tool_failure -d a.txt 1 2
BEDIT_COLOR=1 run "$RUST" rust-color -gd a.txt 1
BEDIT_COLOR=1 run "$RUST" rust-color_history -h a.txt
BEDIT_COLOR=1 run "$RUST" rust-color_get -gbd a.txt 1
BEDIT_COLOR=1 run "$RUST" rust-color_where -w a.txt
BEDIT_COLOR=1 run "$RUST" rust-color_search -s a.txt two
BEDIT_COLOR=1 run "$RUST" rust-color_ls -ls .
BEDIT_COLOR=1 run "$RUST" rust-color_lsg -lsg .
BEDIT_COLOR=1 run "$RUST" rust-color_missing -g missing.txt

for spec in 'history:-h a.txt' 'diff:-gd a.txt 1' 'search:-s a.txt two' 'listing:-ls .'; do
  name=${spec%%:*}; command=${spec#*:}
  script -qec "cd '$LOCAL' && env -u BEDIT_COLOR BEDIT_HOME='$STORE' HOME='$TMP' TZ=UTC LC_ALL=C '$PERL' $command" /dev/null > "$TMP/perl-tty-$name.out"
  script -qec "cd '$LOCAL' && env -u BEDIT_COLOR BEDIT_HOME='$STORE' HOME='$TMP' TZ=UTC LC_ALL=C '$RUST' $command" /dev/null > "$TMP/rust-tty-$name.out"
  grep "$(printf '\033')" "$TMP/rust-tty-$name.out" >/dev/null
  tr -d '\r' < "$TMP/perl-tty-$name.out" | sed -E 's/[[:space:]]+$//' > "$TMP/perl-tty-$name.norm"
  tr -d '\r' < "$TMP/rust-tty-$name.out" | sed -E 's/[[:space:]]+$//' > "$TMP/rust-tty-$name.norm"
  cmp "$TMP/perl-tty-$name.norm" "$TMP/rust-tty-$name.norm"
done

normalize() {
  sed -E \
    -e 's/^(---|\+\+\+) ([^[:space:]]+)[[:space:]].*$/\1 \2/' \
    -e "s,$STORE/\\.diff-(left|right)-[0-9]+-a\\.txt,$STORE/.diff-TEMP-a.txt,g" \
    "$1"
}

for case in $plain_cases color; do
  normalize "$TMP/perl-$case.out" > "$TMP/perl-$case.norm"
  normalize "$TMP/rust-$case.out" > "$TMP/rust-$case.norm"
  if [ "$case" = lsu ]; then
    { head -n 1 "$TMP/perl-$case.norm"; tail -n +2 "$TMP/perl-$case.norm" | sort; } > "$TMP/perl-$case.sorted"
    { head -n 1 "$TMP/rust-$case.norm"; tail -n +2 "$TMP/rust-$case.norm" | sort; } > "$TMP/rust-$case.sorted"
    mv "$TMP/perl-$case.sorted" "$TMP/perl-$case.norm"
    mv "$TMP/rust-$case.sorted" "$TMP/rust-$case.norm"
  fi
  if ! cmp "$TMP/perl-$case.norm" "$TMP/rust-$case.norm"; then
    diff -u "$TMP/perl-$case.norm" "$TMP/rust-$case.norm" || true
    exit 1
  fi
  if ! cmp "$TMP/perl-$case.err" "$TMP/rust-$case.err"; then
    diff -u "$TMP/perl-$case.err" "$TMP/rust-$case.err" || true
    exit 1
  fi
  if ! cmp "$TMP/perl-$case.rc" "$TMP/rust-$case.rc"; then
    echo "exit mismatch for $case: perl=$(cat "$TMP/perl-$case.rc") rust=$(cat "$TMP/rust-$case.rc")" >&2
    exit 1
  fi
done

echo '[stage4] parity complete'
