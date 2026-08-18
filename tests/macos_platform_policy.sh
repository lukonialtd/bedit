#!/bin/sh
set -eu

[ "$(uname -s)" = Darwin ] || { echo '[macos-policy][SKIP] macOS host required'; exit 77; }
fail() { echo "[macos-policy][FAIL] $*" >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/bedit-macos-policy.XXXXXX")
TMP=$(CDPATH= cd -- "$TMP" && pwd -P)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT HUP INT TERM

cargo test --locked --test macos_read_only
cargo test --locked --lib trusted_fs::tests -- --nocapture
cargo test --locked --lib mutation::tests::concurrent_publication_is_complete_across_writer_counts -- --exact --nocapture
cargo test --locked --lib editor::tests
cargo test --locked --lib identity::tests
cargo test --locked --lib paths::tests
cargo test --locked --lib wrapper::tests::changed_save_states_publish_once_and_final_flush_is_idempotent -- --exact
cargo test --locked --lib wrapper::tests::truncate_then_write_is_deferred_without_losing_completed_state -- --exact
cargo test --locked --lib wrapper::tests::session_saves_and_dynamically_added_tracks_share_dual_targets -- --exact
cargo test --locked --lib tui::tests
cargo test --locked --lib mutation::tests::macos_privileged_mirror_remains_fail_closed -- --exact
cargo test --locked --lib mutation::tests::macos_normal_restore_and_get_semantics -- --exact
cargo build --locked --bins
[ "$(target/debug/bedit-rust --version)" = 'bedit 0.1.1' ] || fail 'version boundary'
target/debug/bedit-rust --editor-registry | grep -Fx 'vi bvi' >/dev/null || fail 'editor registry'
tests/real_editor_acceptance.sh
echo '[macos-policy][PASS] normal-user trusted mutation, concurrency, presentation, and real editors'
