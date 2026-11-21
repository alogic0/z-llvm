# Storage-owner decision on the two archived publisher layouts

Keep the original 293-file publisher packet and its receipt. The two named
copies are evidence of failed fixture runs. Only the genuine producer sidecars
can describe or release their workspaces. This decision approves a narrow
discovery change. The collector at `5f10eedb` still stops with
`InvalidWorkspaceScope`. [Exact paths, byte counts and SHA-256 digests](../evidence/archived_workspace_layouts_20261121.json)

## Which records have authority

All three producers are under
`local-state/validations/zig-object-emission-20261121/batch-01/`.
The sealed packet is the `storage-closure-publisher-03` run. Its 58,321-byte
`receipt.json` has SHA-256
`c5bfd7e00acfb99c1e9cb0690a287dd483e96d952b2af064db7fc2beacb562f8`.

| Packet-relative file | Canonical producer | Disposition |
| --- | --- | --- |
| `evidence/diagnosed-01/checks.storage-layout.json` | `storage-closure-publisher-01/checks.storage-layout.json` | Preserve the 821-byte copy as diagnosis evidence. The original records a failed run with retained scratch. |
| `evidence/diagnosed-02/checks.storage-layout.json` | `storage-closure-publisher-02/checks.storage-layout.json` | Preserve the separate 821-byte copy and its own failed-run evidence. The original records retained scratch. |
| `checks.storage-layout.json` | `storage-closure-publisher-03/checks.storage-layout.json` | This 823-byte member of the same receipt is the successful producer's canonical sidecar. Process it normally, including its disposable state and all collection guards. |

The reviewer counted 1,584 suffix matches and found these two noncanonical
paths. Discovery validates each path before checking whether its temporary
tree still exists. The jqz adoption preflight
`1795289804934109367-3364055` predates the corroborating verifier transaction
`1795289895542368991-3369699`. Both automatic cleanup reports recorded zero
removals and zero reclaimed bytes. Their launcher logs identify the scope
error. The separately diagnosed v6
checksum failures concern two renamed evidence paths and retain their own
disposition. [Discovery](../../tools/storage_cleanup/workspaces.zig) ·
[Canonical validator](../../tools/validation/storage_paths.zig)

## Discovery rule approved for implementation

1. Match the complete project-relative copy pathname against the two rows in
   this versioned decision. For each match, verify the pinned receipt at the
   exact packet root and require one receipt row for that relative path with
   its specified size and SHA-256. Verify the copy and genuine producer as
   regular files with guarded reads. Require both to match the specified bytes
   and digest. Validate the producer record at its own path with
   `storage_paths.validate`, including the mirrored temporary root,
   result and diagnostic paths. An unsafe path component, symlink, missing
   file, changed byte or ambiguous binding stops collection. When this packet
   is present, account for both listed copies even if one has disappeared from
   discovery. A checkout with neither the packet nor a listed copy has no such
   dependency.
2. A verified copy contributes zero workspace candidates and zero release
   authority. Protect its evidence and the bindings consulted by the decision
   across planning and mutation. Recheck them under the existing collection
   guards. The sealed packet and its contents must survive any enclosing
   removal candidate. Direct release retains its manifest precheck and its
   canonical validator. At the validator, either archived pathname fails
   with `InvalidWorkspaceScope`.
3. Every other matching file goes through normal discovery. An unlisted
   noncanonical copy fails even if it repeats a known digest or sits under an
   `evidence/` directory. A genuine sidecar at any depth goes through the
   full canonical checks, including the packet's own sidecar. Holds, leases,
   result and release verification, and current manifests continue to govern
   cleanup. Packet membership alone grants no authority.

For new diagnosis packets, save the bytes under a name such as
`checks.storage-layout.snapshot.json` and record the original pathname in
the receipt or provenance record. Keep every name and byte in this already
sealed packet. Its reviewers and the receipt replay are the consumers.
Retirement requires a separately reviewed successor to that evidence.

## Qualification and storage

Before deploying a collector change, exercise ordinary discovery and direct
release in an isolated storage owner. Require both exact copies to yield zero
actions, unchanged canonical actions with and without the archived copies,
and refusal for a changed copy, a copied digest at a third path, a changed
receipt, or a missing or changed original. A malformed canonical path, mirror
or result must still fail. Reverify the entire 293-file inventory and receipt
after the tests. Distinguish a later v6 refusal from a successful collection.

The managed decision check at
`local-state/validations/archived-workspace-layouts-20261121/batch-01/decision-01`
exited 0. It rehashed every receipt member and the receipt before and after
the controls. Both exact copies passed. Seven negative cases produced the
expected jqz assertion diagnostics for an altered copy, an identical copy at
an unlisted path, the packet's canonical sidecar presented as a copy, a
changed receipt, a missing or changed original, and a symlink. Three native
tests exercised the actual canonical validator on all three producers, the
two archived paths, an unlisted path and malformed control fields.
`cases.tsv` has SHA-256
`8b4c5411b424b9b3dfa4b8f43e0a25c01713662eea2fadf1f935a6d4b910f052`.

The assertions, exits and diagnostics remain under that evidence root.
The ordinary workspace finished disposable. Preflight transaction
`1795290576301938445-3409503` hit the scope error with zero removals.
The final collection deferred to an active reader. Its 61,435,904 allocated
scratch bytes await the next eligible collection. Production implementation
and its end-to-end discovery and release checks are outstanding.
