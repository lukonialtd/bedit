#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-stage6.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/bin"

cat > "$TMP/bin/fake-editor" <<'EOF'
#!/bin/sh
set -eu
printf '%s\n' "$@" > "$FAKE_ARGV"
[ -z "${FAKE_EXEC-}" ] || basename "$0" > "$FAKE_EXEC"
if [ "${FAKE_READ_STDIN-0}" = 1 ]; then cat; fi
printf 'editor stdout\n'
printf 'editor stderr\n' >&2
case ${FAKE_MODE-none} in
  write)
    printf 'saved once\n' > "$FAKE_TARGET"
    ;;
  multi)
    printf 'save one\n' > "$FAKE_TARGET"
    sleep 0.10
    printf 'save two\n' > "$FAKE_TARGET"
    sleep 0.10
    ;;
  partial)
    printf 'part' > "$FAKE_TARGET"
    sleep 0.005
    printf 'partial stable\n' > "$FAKE_TARGET"
    sleep 0.08
    ;;
  terminate)
    printf '%s\n' $$ > "$FAKE_PID"
    trap 'printf terminated > "$FAKE_TARGET"; exit 143' TERM
    while :; do sleep 1; done
    ;;
  signal)
    kill -TERM $$
    ;;
  ttybreak)
    stty -echo
    ;;
esac
exit "${FAKE_EXIT-0}"
EOF
chmod 755 "$TMP/bin/fake-editor"

expect() { [ "$1" = "$2" ] || { echo "[stage6][FAIL] ${3-case}: expected '$2', got '$1'" >&2; exit 1; }; }
key() { printf '%s' "$1" | sed 's,^/,,' | sed 's,/,_,g; s,[^A-Za-z0-9._-],_,g'; }
setup() {
  name=$1; base="$TMP/$name"
  mkdir -p "$base/store" "$base/work/subdir"
  printf 'original\n' > "$base/work/a.txt"
  printf 'second\n' > "$base/work/b.txt"
  printf 'excluded\n' > "$base/work/app.log"
}
run_wrapper() {
  impl=$1 base=$2 name=$3; shift 3
  set +e
  (cd "$base/work" && env BEDIT_HOME="$base/store" HOME="$base" BEDIT_EDITOR="$TMP/bin/fake-editor" BEDIT_POLL_SECS=0.01 FAKE_ARGV="$base/$name.argv" "$@" "$impl" -x value -- a.txt) >"$base/$name.out" 2>"$base/$name.err"
  printf '%s' "$?" > "$base/$name.rc"
  set -e
}

# Active Perl boundary: every wrapper passes argv/stdout/stderr/exit unchanged and
# creates a no-edit backup revision for the explicit target.
for wrapper in bed bvi bnano bpico bemacs; do
  setup "perl-$wrapper"; P="$TMP/perl-$wrapper"
  run_wrapper "$ROOT/bin/$wrapper-perl" "$P" basic env FAKE_EXIT=7
  expect "$(cat "$P/basic.rc")" 7 "$wrapper exit"
  printf '%s\n' -x value -- a.txt > "$P/expected.argv"; cmp "$P/expected.argv" "$P/basic.argv"
  grep -Fx 'editor stdout' "$P/basic.out" >/dev/null
  grep -Fx 'editor stderr' "$P/basic.err" >/dev/null
  grep -F "accessed but didn't edit a.txt, revision 1" "$P/basic.out" >/dev/null
done

# Active Perl reports a directly signalled editor through its historical system()
# status contract; Rust preserves that observable exit result.
setup perl-signal-editor; P="$TMP/perl-signal-editor"
run_wrapper "$ROOT/bin/bed-perl" "$P" signal env FAKE_MODE=signal
expect "$(cat "$P/signal.rc")" 0 perl-signalled-editor

# Perl bed is the deterministic reference for tracking/onboarding/save behavior.
setup perl-bed-cases; P="$TMP/perl-bed-cases"
run_wrapper "$ROOT/bin/bed-perl" "$P" write env FAKE_MODE=write FAKE_TARGET="$P/work/a.txt"
grep -F 'accessed and edited a.txt, revision 1' "$P/write.out" >/dev/null
grep -Fx 'saved once' "$P/work/a.txt" >/dev/null

setup perl-new; P="$TMP/perl-new"
(cd "$P/work" && FAKE_ARGV="$P/new.argv" BEDIT_HOME="$P/store" HOME="$P" BEDIT_EDITOR="$TMP/bin/fake-editor" "$ROOT/bin/bed-perl" new.txt) >"$P/new.out" 2>"$P/new.err"
[ -f "$P/work/new.txt" ]

setup perl-multi; P="$TMP/perl-multi"
(cd "$P/work" && FAKE_ARGV="$P/multi.argv" BEDIT_HOME="$P/store" HOME="$P" BEDIT_EDITOR="$TMP/bin/fake-editor" "$ROOT/bin/bed-perl" "$P/work/a.txt" "$P/work/b.txt") >"$P/multi.out" 2>"$P/multi.err"
grep -F 'a.txt, revision 1' "$P/multi.out" >/dev/null; grep -F 'b.txt, revision 1' "$P/multi.out" >/dev/null

setup perl-skip; P="$TMP/perl-skip"
(cd "$P/work" && FAKE_ARGV="$P/skip.argv" BEDIT_HOME="$P/store" HOME="$P" BEDIT_EDITOR="$TMP/bin/fake-editor" "$ROOT/bin/bed-perl" app.log subdir) >"$P/skip.out" 2>"$P/skip.err"
[ ! -d "$P/store/access" ] || [ -z "$(find "$P/store/access" -type f -print -quit)" ]

if [ -z "${BEDIT_RUST_WRAPPER_DIR-}" ]; then
  echo '[stage6] perl boundary complete'
  exit 0
fi

R="$BEDIT_RUST_WRAPPER_DIR"

# Redirected/non-interactive wrappers never honor the interactive splash delay.
setup rust-no-splash; B="$TMP/rust-no-splash"
timeout 1 env BEDIT_SPLASH_MS=3000 BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" FAKE_ARGV="$B/plain.argv" "$R/bed-rust" "$B/work/a.txt" >"$B/plain.out" 2>"$B/plain.err"
! grep -i 'edits backed up by Bedit' "$B/plain.out" >/dev/null

# Default wrapper mapping, without consuming any editor argv.
for mapping in 'bed ed' 'bvi vi' 'bnano nano' 'bpico pico' 'bemacs emacs'; do
  set -- $mapping; wrapper=$1; editor=$2
  ln -sf "$TMP/bin/fake-editor" "$TMP/bin/$editor"
  setup "mapping-$wrapper"; B="$TMP/mapping-$wrapper"
  (cd "$B/work" && env -u BEDIT_EDITOR -u EDITOR PATH="$TMP/bin:/usr/bin:/bin" BEDIT_HOME="$B/store" HOME="$B" FAKE_ARGV="$B/map.argv" FAKE_EXEC="$B/map.exec" "$R/$wrapper-rust" a.txt) >"$B/map.out" 2>"$B/map.err"
  expect "$(cat "$B/map.exec")" "$editor" "$wrapper mapping"
  expect "$(cat "$B/map.argv")" a.txt "$wrapper mapped argv"
done

for wrapper in bed bvi bnano bpico bemacs; do
  setup "rust-$wrapper"; B="$TMP/rust-$wrapper"
  run_wrapper "$R/$wrapper-rust" "$B" basic env FAKE_EXIT=7
  expect "$(cat "$B/basic.rc")" 7 "rust $wrapper exit"
  cmp "$TMP/perl-$wrapper/expected.argv" "$B/basic.argv"
  grep -Fx 'editor stdout' "$B/basic.out" >/dev/null
  grep -Fx 'editor stderr' "$B/basic.err" >/dev/null
  grep -F 'accessed but didn' "$B/basic.out" >/dev/null
  ! grep "$(printf '\033')" "$B/basic.out" >/dev/null
done
setup rust-signal-editor; B="$TMP/rust-signal-editor"
run_wrapper "$R/bed-rust" "$B" signal env FAKE_MODE=signal
expect "$(cat "$B/signal.rc")" "$(cat "$TMP/perl-signal-editor/signal.rc")" rust-signalled-editor

# Stdio inheritance.
setup rust-stdio; B="$TMP/rust-stdio"
printf 'stdin payload\n' | (cd "$B/work" && BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" FAKE_ARGV="$B/stdio.argv" FAKE_READ_STDIN=1 "$R/bed-rust" a.txt) >"$B/stdio.out" 2>"$B/stdio.err"
grep -Fx 'stdin payload' "$B/stdio.out" >/dev/null; grep -Fx 'editor stderr' "$B/stdio.err" >/dev/null

# Final flush, stable repeated saves, and partial-write stability.
setup rust-write; B="$TMP/rust-write"
run_wrapper "$R/bed-rust" "$B" write env FAKE_MODE=write FAKE_TARGET="$B/work/a.txt"
grep -F 'accessed and edited a.txt, revision 1' "$B/write.out" >/dev/null
setup rust-multi; B="$TMP/rust-multi"
run_wrapper "$R/bvi-rust" "$B" multi env FAKE_MODE=multi FAKE_TARGET="$B/work/a.txt"
test "$(find "$B/store/access" -type f -name '*::_::a.txt::_::*' | wc -l)" -ge 2
setup rust-partial; B="$TMP/rust-partial"
run_wrapper "$R/bnano-rust" "$B" partial env FAKE_MODE=partial FAKE_TARGET="$B/work/a.txt"
grep -Fx 'partial stable' "$B/work/a.txt" >/dev/null

# New/multiple/absolute targets, exclusions and directories.
setup rust-targets; B="$TMP/rust-targets"
(cd "$B/work" && FAKE_ARGV="$B/targets.argv" BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" "$R/bpico-rust" "$B/work/new.txt" "$B/work/a.txt" "$B/work/b.txt" app.log subdir) >"$B/targets.out" 2>"$B/targets.err"
[ -f "$B/work/new.txt" ]; grep -F 'new.txt, revision 1' "$B/targets.out" >/dev/null
grep -F 'a.txt, revision 1' "$B/targets.out" >/dev/null; grep -F 'b.txt, revision 1' "$B/targets.out" >/dev/null
! find "$B/store" -type f -print | grep -F 'app.log' >/dev/null
printf 'internal\n' > "$B/store/internal.txt"
(cd "$B/work" && FAKE_ARGV="$B/internal.argv" BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" "$R/bpico-rust" "$B/store/internal.txt") >"$B/internal.out" 2>"$B/internal.err"
! find "$B/store/access" -type f -print | grep -F 'internal.txt' >/dev/null

# Symlink targets retain their explicit path identity and protect the linked file.
ln -s a.txt "$B/work/link.txt"
(cd "$B/work" && FAKE_ARGV="$B/link.argv" BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" FAKE_MODE=write FAKE_TARGET="$B/work/link.txt" "$R/bpico-rust" link.txt) >"$B/link.out" 2>"$B/link.err"
grep -F 'accessed and edited link.txt' "$B/link.out" >/dev/null
grep -Fx 'saved once' "$B/work/a.txt" >/dev/null

# Approved diff failure fallback.
setup rust-fallback; B="$TMP/rust-fallback"; mkdir -p "$B/shims"
printf '#!/bin/sh\nexit 2\n' > "$B/shims/diff"; chmod 755 "$B/shims/diff"
(cd "$B/work" && PATH="$B/shims:/usr/bin:/bin" BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" FAKE_ARGV="$B/f.argv" FAKE_MODE=write FAKE_TARGET="$B/work/a.txt" "$R/bemacs-rust" a.txt) >"$B/f.out" 2>"$B/f.err"
grep -i 'backup-only revision 1' "$B/f.out" "$B/f.err" >/dev/null
[ ! -e "$B/store/edits/$(key "$B/work")::_::a.txt::_::1::_::d" ]

# Wrapper-directed SIGTERM is forwarded, final-flushed, and leaves no child.
setup rust-signal; B="$TMP/rust-signal"
(cd "$B/work" && BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR="$TMP/bin/fake-editor" FAKE_ARGV="$B/sig.argv" FAKE_MODE=terminate FAKE_TARGET="$B/work/a.txt" FAKE_PID="$B/editor.pid" "$R/bed-rust" a.txt) >"$B/sig.out" 2>"$B/sig.err" &
wrapper_pid=$!
tries=0; while [ ! -s "$B/editor.pid" ] && [ "$tries" -lt 100 ]; do sleep 0.01; tries=$((tries + 1)); done
[ -s "$B/editor.pid" ]; editor_pid=$(cat "$B/editor.pid")
kill -TERM "$wrapper_pid"
set +e; wait "$wrapper_pid"; signal_rc=$?; set -e
expect "$signal_rc" 143 signal-status
grep -Fx 'terminated' "$B/work/a.txt" >/dev/null
grep -F 'accessed and edited a.txt, revision 1' "$B/sig.out" >/dev/null
if kill -0 "$editor_pid" 2>/dev/null; then echo '[stage6][FAIL] editor survived wrapper termination' >&2; exit 1; fi

# TTY splash has injected zero delay and exit banner precedes final summary.
setup rust-tty; B="$TMP/rust-tty"
script -qec "cd '$B/work' && BEDIT_SPLASH_MS=0 BEDIT_HOME='$B/store' HOME='$B' BEDIT_EDITOR='$TMP/bin/fake-editor' FAKE_ARGV='$B/tty.argv' '$R/bed-rust' a.txt" /dev/null > "$B/tty.out"
grep -i 'edits backed up by Bedit' "$B/tty.out" >/dev/null
test "$(grep -ic 'edits backed up by Bedit' "$B/tty.out")" -ge 2
banner=$(grep -in 'edits backed up by Bedit' "$B/tty.out" | tail -1 | cut -d: -f1)
summary=$(grep -in 'accessed but didn' "$B/tty.out" | tail -1 | cut -d: -f1)
test "$banner" -lt "$summary"

# Restore terminal modes even if the editor leaves them altered.
setup rust-terminal; B="$TMP/rust-terminal"
script -qec "cd '$B/work' && BEDIT_SPLASH_MS=0 BEDIT_HOME='$B/store' HOME='$B' BEDIT_EDITOR='$TMP/bin/fake-editor' FAKE_ARGV='$B/term.argv' FAKE_MODE=ttybreak '$R/bed-rust' a.txt; stty -a" /dev/null > "$B/term.out"
tr -d '\r' < "$B/term.out" | grep -E '(^|[;[:space:]])echo([;[:space:]]|$)' >/dev/null

# Perl and Rust render a Rust-wrapper revision.
BEDIT_HOME="$TMP/rust-write/store" HOME="$TMP/rust-write" "$ROOT/bin/bedit-perl" -gbd "$TMP/rust-write/work/a.txt" 1 | tail -n 1 | grep -Fx 'saved once' >/dev/null
BEDIT_HOME="$TMP/rust-write/store" HOME="$TMP/rust-write" "$ROOT/target/debug/bedit-rust" -gbd "$TMP/rust-write/work/a.txt" 1 | tail -n 1 | grep -Fx 'saved once' >/dev/null
BEDIT_HOME="$TMP/rust-write/store" HOME="$TMP/rust-write" "$ROOT/target/debug/bedit-rust" -h "$TMP/rust-write/work/a.txt" > "$TMP/raw-cli.out"
! grep -i 'edits backed up by Bedit' "$TMP/raw-cli.out" >/dev/null

# Real editor boundaries installed on the test host.
setup rust-real-ed; B="$TMP/rust-real-ed"
printf '1c\nreal ed\n.\nw\nq\n' | (cd "$B/work" && BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR=/usr/bin/ed "$R/bed-rust" a.txt) >"$B/ed.out" 2>"$B/ed.err"
grep -Fx 'real ed' "$B/work/a.txt" >/dev/null
setup rust-real-vi; B="$TMP/rust-real-vi"
(cd "$B/work" && BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR=/usr/bin/vi "$R/bvi-rust" -es -c 'normal! ggccreal vi' -c wq a.txt) >"$B/vi.out" 2>"$B/vi.err"
grep -Fx 'real vi' "$B/work/a.txt" >/dev/null
setup rust-real-nano; B="$TMP/rust-real-nano"
(cd "$B/work" && BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR=/usr/bin/nano "$R/bnano-rust" --version) >"$B/nano.out" 2>"$B/nano.err"
grep -i 'nano' "$B/nano.out" >/dev/null
setup rust-real-pico; B="$TMP/rust-real-pico"
(cd "$B/work" && BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR=/usr/bin/pico "$R/bpico-rust" --version) >"$B/pico.out" 2>"$B/pico.err"
grep -i 'pico\|nano' "$B/pico.out" >/dev/null

# Real Emacs batch boundary: argv reaches Emacs, its save is final-flushed, and
# the non-TTY wrapper preserves streams/status without UI or unrelated tracking.
setup rust-real-emacs; B="$TMP/rust-real-emacs"
set +e
(cd "$B/work" && timeout 2 env BEDIT_SPLASH_MS=3000 BEDIT_HOME="$B/store" HOME="$B" BEDIT_EDITOR=/usr/bin/emacs "$R/bemacs-rust" --quick --batch a.txt --eval '(progn (goto-char (point-max)) (insert "real emacs\n") (save-buffer) (princ (format "emacs argv:%S\n" command-line-args)) (princ "emacs stdout\n") (message "emacs stderr") (kill-emacs 7))') >"$B/emacs.out" 2>"$B/emacs.err"
emacs_rc=$?
set -e
expect "$emacs_rc" 7 real-emacs-status
grep -F '"a.txt"' "$B/emacs.out" >/dev/null
grep -Fx 'emacs stdout' "$B/emacs.out" >/dev/null
grep -Fx 'emacs stderr' "$B/emacs.err" >/dev/null
grep -Fx 'real emacs' "$B/work/a.txt" >/dev/null
grep -F 'accessed and edited a.txt, revision 1' "$B/emacs.out" >/dev/null
! grep -i 'edits backed up by Bedit' "$B/emacs.out" >/dev/null
! grep "$(printf '\033')" "$B/emacs.out" >/dev/null
expect "$(find "$B/store/access" -type f | wc -l)" 1 real-emacs-tracked-files
BEDIT_HOME="$B/store" HOME="$B" "$ROOT/bin/bedit-perl" -gbd "$B/work/a.txt" 1 | tail -n 1 | grep -Fx 'real emacs' >/dev/null
BEDIT_HOME="$B/store" HOME="$B" "$ROOT/target/debug/bedit-rust" -gbd "$B/work/a.txt" 1 | tail -n 1 | grep -Fx 'real emacs' >/dev/null

echo '[stage6] parity complete'
