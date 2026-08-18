# Real-editor acceptance contract

Release confidence is divided into five non-interchangeable tiers:

1. Rust unit tests prove pure invariants and parsing.
2. Component/integration tests prove stores, discovery filters, identity, and publication seams.
3. Synthetic/fake-editor tests prove error, signal, timing, argv, and failure paths.
4. Real-editor tests execute actual editor binaries through human workflows.
5. Installed-product tests execute ordinary command shims from an isolated production installation.

`tests/real_editor_acceptance.sh` is the release-blocking tier 4/5 gate. In
hosted Linux, vi/Vim, Neovim, Nano, GNU Emacs, ed, and BusyBox vi are mandatory;
an absent mandatory binary is a failure, not a skip. Each child is bounded and
temporary state is removed. Hosted macOS installs Vim, Neovim, Nano, and GNU
Emacs dependencies and requires their real history-producing journeys.

| Editor | Status | Real workflow | Dynamic/repeated/new/control | Installed | Sudo | Platforms |
|---|---|---|---|---|---|---|
| vi/Vim | Linux verified; macOS CI gate | save, `:e`, split/vsplit, revisit, quit | repeated, third/new, `:r`, unchanged, final flush | full transparent + named | policy/component; real privileged unavailable here | Linux, macOS |
| Neovim | Linux verified; macOS CI gate | save, split/vsplit, revisit, quit | dynamic second/third, repeated first file | transparent + named | policy/component | Linux, macOS |
| GNU Nano | Linux verified; macOS CI gate | PTY edit, repeated save, new file, quit | read-file semantics in Stage 8C | transparent routing + named/full PTY | policy/component | Linux, macOS |
| GNU Emacs | Linux verified; macOS CI gate | explicit, visit second, revisit, repeated save, quit | dynamic second, artifact filtering | transparent + named | policy/component | Linux, macOS |
| ed | verified on Linux | real command-language edit/write/quit | explicit file only; descriptors do not support persistent multi-buffer workflow | named | policy/component | Linux |
| Pico | implemented, environment-specific | real GNU Nano compatibility identity and explicit boundaries | no independent read-file buffer on tested implementation | named | policy/component | Linux host when Pico exists |
| BusyBox vi | verified on Linux | real PTY edit/write/quit | explicit file; Stage 8E compatibility | named/path resolution | policy/component | Linux |
| micro, joe, jstar, jed, mcedit | implemented, environment-unverified | synthetic blocking-editor machinery only | not claimed | shim contract only | not real | unverified |
| GViM/MacVim, Neovide/Goneovim, emacsclient | deferred | none | none | not installed as supported shims | none | deferred |

The privileged real-editor tier is separate because it requires disposable
system accounts and repositories. When unavailable, sudo actor, `root_and_user`,
`root_only`, canonical-first publication, mirror ownership, and dynamic target
inheritance remain component evidence and must not be described as real sudo
acceptance.

The escaped small-file `vi a.txt` → `:e b.txt` defect is directly guarded by
`real_vim_dynamic_session.sh`. That test failed on the pre-fix `/proc`-sampling
implementation and now verifies the backup, rendered result, exact counts,
editor identity, filtering, controls, cleanup, and installed transparent path.
