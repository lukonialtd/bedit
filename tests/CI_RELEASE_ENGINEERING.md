# CI and release-engineering contract

`tests/ci_release_engineering.sh` keeps release behavior testable without GitHub:

- `vX.Y.Z` must exactly match the Cargo package version;
- the four native runner targets map to the approved archive names;
- checksum generation contains every required archive exactly once;
- a missing archive or corrupt checksum fails closed;
- pull-request CI and the release-candidate workflow are read-only;
- only the explicit version-tag workflow can publish;
- keyless build provenance remains mandatory for supported repository classes;
- only a user-owned private repository may take the documented temporary
  no-attestation path, with an Actions warning and release-note disclosure;
- workflows reuse the repository packager and metadata validator;
- Linux archives use install/edit/uninstall verification, while macOS archives
  use native metadata and explicit installation-fail-closed verification.

The private-repository policy does not bypass artifact completeness or checksum
verification, the reusable release gates, or native build verification. It does
not ignore an attestation error: the attestation step is selected for every
repository outside the explicit private-plus-user-owner condition, and normal
Actions failure semantics prevent the later publication step from running.
`SHA256SUMS` remains mandatory in both branches.

GitHub-hosted execution remains environment-specific evidence. macOS CI proves
native build, library-level history presentation, metadata commands, archive
architecture, and the clear unsupported trusted-install error. It does not
claim history-producing editor discovery, user/system installation, or
privileged mirroring while trusted-FD mutation is Linux-only.
