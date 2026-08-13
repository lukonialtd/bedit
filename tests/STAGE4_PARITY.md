# Stage 4 read-only parity matrix

`tests/stage4_parity.sh` builds a deterministic legacy repository directly in a
temporary directory, queries it with active Perl Bedit, then compares the separate
`bedit-rust` development binary against the same state. It checks stdout, stderr,
and exit status independently.

| Area | Covered boundary behavior |
| --- | --- |
| Dispatch | no arguments, help aliases, unknown command, standalone `--` handling |
| History | global/basename/alias, local-first primary rows, `other` rows, ordering, tags, empty tags |
| Get | latest/explicit, backup, diff, rendered, repeated mode letters, backup-only rendered state, missing revision/diff |
| Where | basename, absolute path, alias, multiple same-basename paths, invalid input |
| Diff | rendered-to-live, two revisions in both directions, identical revisions, aliases, bad/missing revisions, failed `diff(1)` |
| Search | global/file/alias, cross-directory same-basename discovery, backup and diff hits, grouping, no match, empty/invalid input |
| Listings | current/default, `.`, directory, quoted global `*`, shell-expanded multi-operand global behavior, empty scope, `-lsf`, `-lsu`, `-lsg`, unknown `-ls` suffix |
| Output | redirected plain output, forced color for every output family, real pseudo-TTY color for history/get-diff/search/listing, local errors on stdout, raw errors on stderr |

The only normalisations are documented in `tests/BEHAVIOR.md`.
