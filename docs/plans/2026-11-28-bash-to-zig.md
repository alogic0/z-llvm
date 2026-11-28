# Bash-to-Zig implementation and verification

Oleg requested implementation and independent review of the Bash inventory at revision `9d6ea3ce`. The first three work packages have separate implementation owners. Each owner delivers code, focused regression fixtures and a managed receipt. The coordinator reviews the diff, checks positive and adverse outcomes against the original CLI and records the final workspace dispositions.

| Order | Work package | Acceptance gate |
| --- | --- | --- |
| 1 | Add explicit layout/report pairs to the existing Zig storage accounting tool. Keep the provider-switch verifier entry point. | Compare the ledger with Bash using recorded and synthetic transactions. Check action and journal binding, duplicate or missing actions, changed identities, inaccessible ancestors, already-present and dangling-link roots, exact integers, and error diagnostics. Preserve the existing accounting modes. |
| 2 | Move the trace auditor's CLI fixture to Zig. | Through the public wrapper, exercise six streams and check independent SHA-256, classifications, counts, symlink refusal and output preservation on overwrite. |
| 3 | Move archival fixture supervision into Zig. | Exercise the actual pinned Docker image, read-only mounts, private tmpfs and owner lock. Check interruption status 137 for the owner, 143 for the container, absence by container ID, real private qualification and child status propagation. |
| 4 | Use a native publisher for fresh quoted-scan packets. | Compare receipt bytes and digest against the previous publisher on the same frozen inputs, repeat publication, and reject changed inputs, conflicting output and bad query inputs. Preserve the byte-bound publisher and query revisions that sealed packets reference. |
| 5 | Move managed validation and cleanup command policy into Zig behind stable bootstrap entry points. | Use disjoint synthetic storage owners to exercise command argv, detached source roots, inherited caches, pre-collection, locks, release requests, status precedence and terminal maintenance. Qualify the combined launchers before installing the new entry points in the live checkout. |

The provider-switch link/measure experiment and the optimizer provider-build study are historical consumers. A new experiment using those recipes triggers the driver and provider-PID follow-ups. Existing sealed receipts, pinned sampling helpers and historical stage copies are replay inputs. The eleven native migration wrappers and the storage-closure compiler bootstrap continue serving their existing callers.

## Managed validation and storage

Use change-impact validation with the pinned Zig. The evidence root is `local-state/validations/bash-to-zig-20261128/batch-01`. Each attempt gets a fresh stage with its own `retention.md`, native result and logs. Use `tools/run-validation` for all builds and fixtures. Executables, compiler caches, temporary packets and deliberately malformed fixture trees belong to the stage's workspace. Tear down synthetic traps and aliases after testing. A failed workspace remains until diagnosis and explicit release. Keep small receipts, parity results and case diagnostics in the evidence root. Existing archived packets have independent retention.

Use focused fixtures while the SDK distribution run is active. The coordinator checks native and outer statuses, follows up on deferred collection and records either native physical removals or a named live reader and the next collection boundary. The coordinator also checks changes to launcher interfaces against the existing storage CLI tests before integrating them.

The storage agent owns the ledger. The trace agent owns the trace fixture and then the quoted-scan publisher. The archive agent owns Docker supervision. At Oleg’s request, agent `01a20bb4-28de-75d2-82eb-4b09c5429cc1` takes over the launcher implementation in the detached checkout `local-state/worktrees/launcher-policy-20261128`. The four implementation assignments use CPU sets 2/10, 3/11, 4/12 and 5/13 respectively. Agent `01a20bb4-0ac2-7f41-b97f-57907329fc0a` independently reviews the ledger, trace, archive and publisher evidence. The coordinator owns integration and final readback. The SDK validation retains its own lease and schedule.

## Verified results

Stage paths below are relative to the batch evidence root. The qualifying child, managed check and outer launcher all exited zero for each accepted stage.

| Port | Commit | Evidence and outcome |
| --- | --- | --- |
| Storage verifier | `867bde0a` | `ledger-02/pair-qualification.json` records 24 Bash parity cases. G3 action 29 reclaimed 92,864,512 bytes. Reversed inputs retained their order and the exact total of 9,007,199,254,741,001 bytes. Both older accounting modes reproduced their saved output bytes. |
| Trace auditor CLI fixture | `c6627d6b` | `trace-01` matched all six original streams and their stable audit fields. Refusal logs cover a symlink and a pre-existing output. The injected wrong digest produced a jqz assertion and exit 1. |
| Archival fixture | `f5ca4da4` | `archive-02` verified seven signal and child-exit cases. `archive-05` recovered the exact eight-event producer in a private read-only mount and verified 24 deliveries, both saved packets, owner exit 137, container exit 143 and container removal. The existing nine-event producer triggers the same historical contract error in Bash and Zig. |
| Fresh quoted-scan publisher | `af694859` | `publish-02` produced byte-identical 13,271-byte Bash and Zig receipts for 68 members. SHA-256 was `9b175af080081d34af539e0c128cf8ae83781b347768a987d17af5d6795ae0f5`. Concurrent publication, changed members, conflicting receipts and symlink outputs were exercised. |
| Validation launcher and terminal cleanup | `f31d1b68` | `launcher-02` exercised literal argv, detached source roots, inherited caches, locks, release and collection failures, producer exit precedence and whole-compiler workspace cases. All eight integrated source blobs match `launcher-02/qualified-blobs`. The detached implementation checkout was removed after integration. |

After integration, `integration-01` invoked the public `tools/run-validation` launcher with the maintained accounting tool and the historical G3 layout/report pair. The full 832-byte output matched the original Bash ledger. The child, managed receipt and outer launcher all returned zero.

All 13 migration workspaces were physically removed. The SDK terminal collection reclaimed 860,000,256 allocated bytes from ten workspaces. After the SDK released its lease, the coordinator published the diagnosed releases for `ledger-01`, `archive-03` and `archive-04`. Their collection reclaimed 225,497,088 allocated bytes. The managed verifier matched all 13 layouts to their native report actions, journal entries and filesystem absence. Its ledger accounts for **1,085,497,344 allocated bytes** across 12,270 files. The verifier’s own workspace was collected separately. [Per-workspace ledger](../../local-state/validations/bash-to-zig-20261128/batch-02/final-readback-01/checks.log) · [Final storage disposition](../../local-state/validations/bash-to-zig-20261128/batch-01/maintenance.md)
