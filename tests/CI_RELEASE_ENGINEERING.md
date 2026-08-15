# CI and release-engineering contract

`tests/ci_release_engineering.sh` keeps release behavior testable without GitHub:

- `vX.Y.Z` must exactly match the Cargo package version;
- the four native runner targets map to the approved archive names;
- checksum generation contains every required archive exactly once;
- a missing archive or corrupt checksum fails closed;
- pull-request CI and the release-candidate workflow are read-only;
- only the explicit version-tag workflow can publish;
- workflows reuse the repository packager, metadata validator, and archive
  installability verifier.

GitHub-hosted execution remains environment-specific evidence. In particular,
the macOS job must actually pass `tests/stage8d_macos_discovery.sh` before its
real Vim/Emacs `lsof` boundary can be accepted; YAML presence is not proof.
