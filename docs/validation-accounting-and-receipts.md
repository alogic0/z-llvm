# Accounting and sealing a validation packet

Use these commands in a new validation after its producing stages and review consumers have closed. The experiment owner still releases products, runs the native collector, records its exit/log/report path and constructs the candidate from the experiment's audited inventory. Keep the batch serialization lock around heavy stages. Give each command its own managed output and retention note.

## Account for storage

The following example assumes the producer group has a `readback-01` stage and a `storage/close-01` collector attempt. Run from the storage project root with Bash.

```bash
batch=local-state/validations/example/batch-01
group=$batch/experiment-01
out=$batch/storage-account-01
expected_layouts=5  # From this example group's producer plan
layouts=("$group"/*/checks.storage-layout.json)
flock "$batch/runtime-serialization.lock" tools/run-validation \
  --output-root "$out" checks account_validation_storage \
  "$PWD" "$group/storage/close-01" "$group/readback-01/checks.storage-layout.json" \
  "$PWD/$out/verified" "$expected_layouts" "${layouts[@]}"
```

Read `verified/final.json` after the managed command succeeds. The disposition includes the checked terminal collector, each removed root with its native report and journal action index, allocated file bytes, and the status and reason for each physically present root. A terminal integrity failure can leave an action ready with a null per-action reason. In that case use the checked terminal report and collector log for the reason. Pass the expected count and every layout in the intended scope exactly once. Paths in collector evidence and layout arguments are project-relative. The separate work directory must be new and its parent must exist. The command discovers reports from the group's stage launcher logs and storage attempt logs. If the experiment publishes a group-level summary, use the checked output of its successful attempt.

For a single workspace released to automatic collection, the native observer waits for the matching completed apply report. Run the prebuilt validation tool outside the shared timing lock and the storage reader lease so that the collector can finish. Give it a fresh evidence directory under the observation owner.

```bash
"$account_tool" observe "$PWD" "$group/checks-01/checks.storage-layout.json" "$PWD/$out/observation"
```

Use an absolute path for the new observation directory. The observer limits the search to transactions newer than the managed stage start. Physical removal, a flushed journal and intermediate report states can occur separately. The observer publishes `removed.json` after exactly one completed apply report matches the root and the maintained layout, action, journal and allocation checks pass.

### Reconcile a whole batch

Use `reconcile` when a batch needs an ordered storage ledger across native collector transactions. The command takes the storage project, batch, scope, new output directory, discovery mode and inclusive transaction time floor. Run the accounting stage outside the measured batch so its own active workspace stays outside discovery. The new output directory's parent must exist. The batch and time-marker file can be project-relative or absolute under the specified storage project.

```bash
out=local-state/validations/example-accounting/batch-01/interim-01
final_out=local-state/validations/example-accounting/batch-01/final-01
tools/run-validation --output-root "$out" checks account_validation_storage \
  reconcile "$PWD" "$batch" interim "$out/account" direct --since-ns 1795858600000000000

tools/run-validation --output-root "$final_out" checks account_validation_storage \
  reconcile "$PWD" "$batch" final "$final_out/account" recursive --since-file "$batch/bundle-01/retention.md"
```

`direct` selects `*/checks.storage-layout.json` and sorts the full paths bytewise, skipping hidden stage directories. `recursive` uses `zigrep --no-config --hidden --no-ignore --files -g '*.storage-layout.json'` and preserves its order in `layouts.txt`. Both modes take either floor. The file-based floor truncates the marker's modification time to whole Unix seconds, then converts to nanoseconds.

The output directory must be disjoint from the declared workspaces. Its parent is opened without following symlinks. The command publishes the directory once both ledgers are ready. `SCOPE-storage.jsonl` contains a row for each layout. `SCOPE-removals.jsonl` contains its removed rows in the same order, with each allocation count taken from the verified native action and journal. A present workspace retains its layout state and lifetime in interim scopes. The literal scope `final` requires physical absence and exactly one verified removal for every layout. An empty discovery, conflicting evidence or existing destination fails the command. Standard output contains one `true` for each verified removal, followed by counts grouped by disposition.

## Publish and recheck a receipt

The publisher evaluates the named policy in process using the pinned query library. Each `--bind` captures a member through the file audit library, compares those bytes with the member's size and SHA-256, then frames that same buffer as a JSON sequence. Each evaluation records its status, policy snapshot, input identity, stdout and diagnostic in the new work directory.

For a new single-stage validation with `checks.json` and `verification.txt`, construct the candidate outside the packet and then publish it. Here `packet` is the completed managed stage. `out` is the planned managed publication stage. Run the inventory and projection inside the publication stage's existing managed launcher, where `ZLLVM_TEMP_ROOT` is defined.

```bash
packet=local-state/validations/example/batch-01/next-01
policy="$PWD/tools/validation/future_validation"
candidate="$ZLLVM_TEMP_ROOT/candidate.json"
"$ZIG_FILE_AUDIT" scan "$PWD/$packet" --hash --max-depth 0 |
  jqz -e --arg stage next-01 -f "$policy/construct-validation-result.jqz" > "$candidate"
zig run -O ReleaseFast tools/publish_validation_receipt.zig -- \
  publish "$PWD" "$packet" "$policy/validation-result.jqz" "$candidate" \
  "$ZLLVM_RUN_ROOT/publication" --bind checks checks.json --arg stage next-01
zig run -O ReleaseFast tools/publish_validation_receipt.zig -- \
  recheck "$PWD" "$packet" "$policy/validation-result.jqz" "$candidate" \
  "$ZLLVM_RUN_ROOT/recheck" --bind checks checks.json --arg stage next-01
```

Set `pipefail` in the enclosing launcher. The validation-result policy selects the two named members. Each experiment supplies its own construction and membership rules. The command hashes all declared members and checks the candidate twice under the packet directory lock. It publishes complete bytes without replacement, rereads the visible receipt and then creates `receipt.sha256` atomically. Readers requiring a finished publication use `recheck`. Repeating `publish` with the original candidate repairs an interruption between the two files. A conflicting receipt or digest fails. `verify` checks one candidate and returns its digest without writing into the packet, including for older packets that predate the digest sidecar.

Policy input is the receipt. `$receipt[0]` also retains the original object across jqz pipeline stages. A successful policy emits exactly one array of additional project-relative identities within the packet. Ordinary `files` or `members` paths are packet-relative. The command checks path, byte count and SHA-256 for both sets. A binding such as `--bind report readback-01/report.json` requires the file to be a receipt member and provides `$report[0]` and `$report_path`. `--stage trace trace-01` checks the recorded launcher exit and managed result and adds the directory to `$finished`. `--closure storage.json OWNER` authenticates a member with the project's storage closure verifier and makes its name available in `$closed`.

For a future Select.body packet using the same evidence contract as the saved seal, pass the completed candidate and this argument set to the same command:

```bash
publish "$PWD" "$group" "$policy/select-current.jqz" "$candidate" \
  "$ZLLVM_RUN_ROOT/publication" \
  --stage inputs inputs-01 --stage build build-01 --stage trace trace-01 \
  --stage ordinary ordinary-01 --stage readback readback-01 --arg storage_stage close-01 \
  --bind report readback-01/report.json --bind ledger storage/final.json
```

Use the actual stage names on retries. The eight-event policy verifies the required build, replay and storage members. Its event names are `plan`, `binary-ready`, `first-attempt`, `six-returns`, `seventh-attempt`, `first-cost`, `traced-output` and `comparisons-ready`.

For each event the producer seals `handoff/<event>.message` and `handoff/notifications/<event>/<recipient>/accepted.txt` for both `01a1f063-a071-7603-b797-a927dcf66233` and `01a1ed95-6d13-7532-803a-576eed555ef8`. The policy checks those 24 distinct project-relative delivery identities. Each file must match its audited size and SHA-256. The seal permits an empty message and requires a nonempty acceptance file. The notification launcher checks the queue acknowledgment against the recipient when it writes the marker. The seal treats the marker contents as opaque bytes.

Use this eight-event policy with the adopted receipt command for this contract. A successor with different fields or delivery recipients supplies its own named policy.

The two `*-original.jqz` policies are archival, verify-only rules for the independently checked receipts below. The publisher supplies reserved `$receipt_mode` and `$receipt_sha256` bindings. The latter hashes the exact candidate bytes used in the private jqz input snapshot. Archival `verify` also checks the recorded physical members and required evidence.

| Policy | Frozen receipt SHA-256 |
| --- | --- |
| `quoted-scan-original.jqz` | `0812db0cf45de243e7e2fb32f24e4a382fe5c1b996f9fa134c2d30c4879ff1c1` |
| `select-attempts-original.jqz` | `e4f9fe298eb2f22099eb143fb80645e887a12f347d4914cac008d3d933b2065c` |

The managed `qualify_validation_receipt` command runs the archive controls in a Docker tmpfs. It requires the local Alpine 3.19 image pinned in `tools/run-archival-fixture`, the pinned Zig installation, jqz and zig-file-audit. The original project and source are read-only mounts. Both historical and synthetic packet copies, including raw trace and layout filenames, exist in the private mount. Only commands, diagnostics, candidate receipts, identities and test results go to the stage evidence directory. Container paths beginning with `/results` refer to that directory.

The managed host process holds a file lock throughout the run. A process in the container waits for its release and terminates the view if the owner exits. Each qualification first kills a fixture lock holder while both guarded filenames exist in tmpfs and checks the container's exit and removal. See `isolation/interruption.result`, `isolation/archive.result` and the corresponding mount records. The archive CLI commands against the genuine packets are in `saved/commands.json`. The negative CLI commands and their stderr are in `archive-controls/`.

## Poll a progress stream

The standalone poller evaluates the captured policy bytes with the same query library as the publisher. The bounded retry reader compiles its named policy once and starts a fresh stream for each chunk. It frees each chunk and its decoded cursor before the next poll. A successful chunk publishes its cursor and notifications together.

The emission owner decides whether a future producer adopts the reader. Two producer scripts establish its scope. The Select.body producer watches the first and seventh completed retry returns and its stage exit and delivery records. The developer Zig phase producer reads application reachability, object-byte and elapsed-time events. The reader handles the append-only event streams. Each producer owns its terminal conditions and delivery records. See the November 21 batch scripts `select-body-current-attempts-01/watch.sh` and `developer-zig-phase-breakdown-01/watch-checkpoints.sh`.

The independent Select.body review has its own readiness condition. Its `select-body-current-attempts-review-01/resume-review.sh raw` waits for the aggregate-only stage's `verified.json`, acquires the batch lock, runs `read-final.sh` against both live products and resumes the existing reviewer thread. The registered review, product release and frozen measurements belong to their current owners.

For a future producer, select `application-checkpoints.jqz` or `retry-checkpoints.jqz` according to the stream. A poll reads up to 256 KiB of newly appended data. Poll again to drain a backlog. Give the reader a stable state directory and use a fresh query-log directory under the managed temporary workspace for each call.

```bash
zig run -O ReleaseFast tools/poll_validation_progress.zig -- \
  "$stream" "$policy/retry-checkpoints.jqz" "$state_dir" "$ZLLVM_TEMP_ROOT/poll-$poll_number"
```

The input stream must be append-only. Each poll reads the policy bytes once, records their SHA-256 and gives jqz a private snapshot of those bytes. The reader commits the byte offset, trailing partial line, occurrence counts and notifications in one atomic replacement of `progress.json`. Stream replacement, observed truncation and a changed policy require a new state directory. Consume `notifications` by stable checkpoint key. An existing delivery service can use that key with its per-recipient acceptance record. The application owner controls when elapsed-time notices remain eligible.

## Read bounded Select.body retry returns

The Implementer's prospective reader reports each completed original-form return for `codegen.aarch64.Select.body`. Each row carries the iteration, proposed legalizer, proposal and bracket sequences, observed refusal detail, outcome and native `retry_end.details.elapsed_ns`. The ordinary profile supplies its own aggregate retry time and count.

For a growing stream, use one persistent cursor directory per trace. Give each poll fresh query scratch inside its managed stage. The following commands run inside that stage's launcher. Repeat them when more bytes are available, incrementing `poll_number`. The reader consumes up to 256 KiB per call. The second command prints the completed rows even when the next return is still open.

```bash
rule="$PWD/tools/validation/future_validation/select-retry-events.jqz"
mkdir -p "$state"
"$ZIG" run -O ReleaseFast tools/poll_validation_progress.zig -- \
  "$stream" "$rule" "$state" "$ZLLVM_TEMP_ROOT/poll-$poll_number"
"$ZIG" run -O ReleaseFast tools/read_select_retries.zig -- rows "$state/progress.json"
```

For an independent terminal packet, start in the project root. Set `group` to a **fresh** project-relative managed group. Prepare its plan and retention notes for `readback-01`, `seal-01` and `storage/close-01`. Set `parent` to the sealed producer's project-relative directory and `digest` to its independently approved receipt SHA-256. The trace and ordinary profile arguments are paths in that receipt's member inventory. The bounded qualification used `trace-01/profile.events.jsonl` and `ordinary-01/profile.json` from the packet with digest `ae37c353edeb42fc58dc6d1c52d5549026d141f4211df48fe6c2de6af624765d`. This reads the two identified inputs and publishes a separate child receipt. The parent keeps its own delivery contract.

```bash
set -euo pipefail
export ZIG=/path/to/pinned/zig
# Set group, parent, digest and the batch's shared timing lock first.
readback="$group/readback-01"
seal="$group/seal-01"
owner="$group/storage/close-01"
flock "$lock" tools/run-validation --output-root "$readback" checks read_select_retries \
  "$parent" "$digest" trace-01/profile.events.jsonl ordinary-01/profile.json \
  > "$readback/launcher.log" 2>&1

rc=0
flock "$lock" tools/clean-storage --minimal --apply > "$owner/collector.log" 2>&1 || rc=$?
printf '%s\n' "$rc" > "$owner/terminal.exit"
test "$rc" = 0
zigrep --no-config -o 'local-state/retirements/automatic-storage-cleanup/[0-9]+-[0-9]+/report\.json$' \
  "$owner/collector.log" > "$owner/collection.path"

flock "$lock" tools/run-validation --output-root "$seal" checks seal_select_retries \
  "$readback" "$owner" "$digest" > "$seal/launcher.log" 2>&1
```

The readback drains the incremental poller to the end of the sealed trace and checks its terminal counters. Its `readback.json` contains the ordered returns and separately identified ordinary aggregate. The seal calls the public storage command for the readback layout, then calls public `publish` and `recheck` with `select-retry-readback.jqz`. Read `commands/commands.json` in each managed stage for the actual arguments and exits. The group receipt binds the readback, cursor, successful managed result, exact layout and physical ledger. The documented `recheck` command in the seal command log can be repeated with a fresh work directory. Close the seal workspace through ordinary managed collection and record its own removal outside the child receipt.

At publication and recheck the child policy compares the ordered opening and closing brackets to the cursor, including every native elapsed time. It also checks the terminal retry count, proposal, iteration and refusal for each published row.
