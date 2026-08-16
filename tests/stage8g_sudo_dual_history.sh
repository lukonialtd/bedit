#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

cargo test identity::tests
cargo test config::tests::sudo_targets_are_root_canonical_and_optional_owned_user_mirror
cargo test mutation::tests
cargo test wrapper::tests::session_saves_and_dynamically_added_tracks_share_dual_targets
tests/stage8f_sudo_history.sh

echo '[stage8g] sudo dual-history publication complete'
