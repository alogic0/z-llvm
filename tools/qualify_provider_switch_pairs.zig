//! Compare the public verifier with the frozen Bash entry point, using only
//! disjoint synthetic roots and one read-only historical G3 transaction.
const std = @import("std");
const rec = @import("validation/future_records.zig");
const u = rec.u;
const j = u.json;
const S = []const u8;
const cwd = std.Io.Dir.cwd();
const Rules = "tools/validation/provider_switch_storage/";
const stage = "local-state/validations/explicit-pairs/batch-01/a stage";
const root = "local-state/tmp/validations/explicit-pairs/batch-01/a stage/.workspaces";
const names = [_]S{ "first", "second" };
const tx = "local-state/retirements/automatic-storage-cleanup/13-2";
const report = tx ++ "/report.json";
const journal = tx ++ "/actions.jsonl";
const first = stage ++ "/first.storage-layout.json";
const second = stage ++ "/second.storage-layout.json";
const amounts = [_]i64{ 9_007_199_254_740_993, 8 };
const sum = amounts[0] + amounts[1];
const old = "9d6ea3cecc9f11af9867cab88ac83012a394f2b8";
const Runner = @import("validation/runner.zig").Runner;

const Harness = struct {
    c: *u.Context,
    tmp: S,
    out: S,
    project: S,
    bash: S,
    native: S,
    runner: Runner,
    count: usize = 0,

    fn write(h: Harness, name: S, bytes: S) !void {
        const path = try h.c.join(&.{ h.project, name });
        try h.c.mkdir(std.fs.path.dirname(path).?);
        try h.c.write(path, bytes);
    }
    fn json(h: Harness, name: S, v: anytype) !void {
        try h.write(name, try std.json.Stringify.valueAlloc(h.c.a, v, .{}));
    }
    fn initFixture(h: Harness) !void {
        var actions = u.array(h.c.a);
        for (names, amounts, [_]S{ first, second }, 0..) |key, amount, layout, i| {
            const path = try h.c.fmt(root ++ "/{s}", .{key});
            try h.json(layout, .{ .schema = "zllvm-storage-workspace-v1", .evidence_root = stage, .key = key, .temporary_root = path });
            const identity = try rec.fileIdentity(h.c, try h.c.join(&.{ h.project, layout }), layout);
            const action = try u.toValue(h.c.a, .{
                .path = path,
                .producer = layout,
                .run_root = stage,
                .kind = "temporary_workspace",
                .metadata = .{ .kind = "directory" },
                .status = "removed",
                .reason = @as(?S, null),
                .allocated_bytes = amount,
                .reclaimed_file_bytes = amount,
                .file_count = amounts[0] + @as(i64, @intCast(i)),
                .measured = true,
                .retained = .{.{ .path = layout, .sha256 = try j.str(identity, "sha256") }},
            });
            try u.add(&actions, action);
        }
        try h.json(report, .{
            .schema = "zllvm-storage-cleanup-v1",
            .mode = "apply",
            .status = "complete",
            .current_integrity_verified = true,
            .removed = 2,
            .reclaimed_allocated_file_bytes = sum,
            .actions = actions,
        });
        try h.write(journal, try h.c.fmt(
            "{{\"phase\":\"removed\",\"action\":0,\"reclaimed_file_bytes\":{d}}}\n" ++
                "{{\"phase\":\"removed\",\"action\":1,\"reclaimed_file_bytes\":{d}}}\n",
            .{ amounts[0], amounts[1] },
        ));
    }

    fn both(h: *Harness, name: S, project: S, args: []const S, expected: u8, diagnostic: ?S) !S {
        const c = h.c;
        var previous: ?S = null;
        for ([_]S{ "bash", "zig" }, 0..) |engine, i| {
            if (std.mem.eql(u8, name, "changed-evidence")) {
                // Restore original bytes and reset the injection before each implementation.
                try h.initFixture();
                try c.write(try c.join(&.{ h.tmp, "audit-count" }), "first");
            }
            var argv: std.ArrayList(S) = .empty;
            if (i == 0) try argv.append(c.a, "bash");
            try argv.append(c.a, if (i == 0) h.bash else h.native);
            try argv.append(c.a, project);
            try argv.appendSlice(c.a, args);
            const stem = try c.fmt("{s}/{s}-{s}", .{ h.out, name, engine });
            const res = try h.runner.run(argv.items, stem, &c.env, .{ .cwd = h.tmp });
            const output = try c.read(try c.fmt("{s}.stdout", .{stem}));
            const errors = try c.read(try c.fmt("{s}.stderr", .{stem}));
            if (!res.completed or res.code != expected or (expected != 0 and (output.len != 0 or errors.len == 0)))
                return c.fail("expected {s}/{s} exit {d}, saw {d}, stdout {d}, stderr {d}", .{ name, engine, expected, res.code, output.len, errors.len });
            if (diagnostic) |d| if (std.mem.indexOf(u8, errors, d) == null)
                return c.fail("missing {s} in {s}/{s} stderr", .{ d, name, engine });
            for ([_][3]S{
                .{ "changed-evidence", "Storage records changed during verification", "StorageEvidenceChanged" },
                .{ "present", "Workspace still present", "RemovedRootPresent" },
                .{ "inaccessible-ancestor", "Cannot inspect workspace ancestor", "AccessDenied" },
                .{ "dangling-root", "Symlink in workspace path", "SymlinkInWorkspacePath" },
                .{ "dangling-ancestor", "Symlink in workspace path", "SymlinkInWorkspacePath" },
                .{ "duplicate-action", "Duplicate report action", "DuplicateAction" },
                .{ "missing-action", "Missing report action", "MissingRemoval" },
            }) |failure| {
                if (std.mem.eql(u8, failure[0], name) and std.mem.indexOf(u8, errors, failure[i + 1]) == null)
                    return c.fail("wrong failure in {s}/{s}: {s}", .{ name, engine, errors });
            }
            if (previous) |bytes| if (!std.mem.eql(u8, output, bytes)) return error.LedgerBytesDiffer;
            previous = output;
        }
        h.count += 1;
        return previous.?;
    }
};

fn priorModes(h: *Harness) !void {
    const c = h.c;
    const batch = "local-state/validations/zig-object-emission-20261121/batch-01/";
    const group = batch ++ "developer-zig-phase-breakdown-01";
    const source = try c.join(&.{ c.root, "tools/account_validation_storage.zig" });
    const zig = c.env.get("ZIG") orelse "zig";
    const saved = try c.read(try c.join(&.{ c.root, group ++ "/storage/final.json" }));
    const rows = try j.arr((try j.parse(c.a, saved)).value, "removed_roots");
    var argv: std.ArrayList(S) = .empty;
    try argv.appendSlice(c.a, &.{
        zig,                                                "run",                                   "-O", "ReleaseFast", source, "--", c.root, group ++ "/storage/close-01",
        group ++ "/readback-01/checks.storage-layout.json", try c.join(&.{ h.tmp, "account-work" }), "8",
    });
    for (rows) |row| try argv.append(c.a, try j.str(row, "layout"));
    const account = try c.join(&.{ h.out, "prior-account" });
    try h.runner.require(argv.items, account, &c.env);
    if (!std.mem.eql(u8, saved, try c.read(try c.fmt("{s}.stdout", .{account})))) return error.PriorAccountDiffers;

    const observe = try c.join(&.{ h.out, "prior-observe" });
    try h.runner.require(&.{
        zig,                                                                                  "run",                                   "-O", "ReleaseFast", source, "--", "observe", c.root,
        batch ++ "select-body-current-release-audit-01/checks-01/checks.storage-layout.json", try c.join(&.{ h.tmp, "observe-work" }),
    }, observe, &c.env);
    const expected = try c.read(try c.join(&.{ c.root, batch ++ "select-body-current-release-audit-01/storage.json" }));
    if (!std.mem.eql(u8, expected, try c.read(try c.fmt("{s}.stdout", .{observe})))) return error.PriorObserveDiffers;
}

fn qualify(h: *Harness) !void {
    const c = h.c;
    const old_dir = std.fs.path.dirname(h.bash).?;
    try c.mkdir(old_dir);
    for ([_]S{ "verify", "file-identity.jqz", "workspace.jqz", "journal.jqz", "ledger.jqz" }) |file| {
        try c.write(try c.join(&.{ old_dir, file }), try c.capture(&.{ "git", "show", try c.fmt(old ++ ":" ++ Rules ++ "{s}", .{file}) }));
    }
    try priorModes(h);
    const genuine = try h.both("genuine", c.root, &.{
        "local-state/validations/optimizer-verification-20261127/batch-01/reviewer-port-02/checks.storage-layout.json",
        "local-state/retirements/automatic-storage-cleanup/1795797921810740603-1253658/report.json",
    }, 0, null);
    const g3 = (try j.parse(c.a, genuine)).value;
    if (try j.integer(try j.field(g3, "total_scoped_allocated_file_bytes")) != 92_864_512 or
        try j.integer(try j.field((try j.arr(g3, "stages"))[0], "action")) != 29) return error.WrongG3Ledger;

    try h.initFixture();
    const pair = [_]S{ first, report };
    const both = try h.both("order-large-integers", h.project, &.{ second, report, try c.join(&.{ h.project, first }), try c.join(&.{ h.project, report }) }, 0, null);
    const ledger = (try j.parse(c.a, both)).value;
    const rows = try j.arr(ledger, "stages");
    if (rows.len != 2 or try j.integer(try j.field(ledger, "total_scoped_allocated_file_bytes")) != sum) return error.WrongTotal;
    for (rows, [_]usize{ 1, 0 }) |row, index| {
        if (try j.integer(try j.field(row, "action")) != index or try j.integer(try j.field(row, "reclaimed_allocated_file_bytes")) != amounts[index] or
            try j.integer(try j.field(row, "files")) != amounts[0] + @as(i64, @intCast(index))) return error.WrongRow;
    }
    _ = try h.both("usage", h.project, &.{first}, 2, "usage:");
    _ = try h.both("duplicate-layout", h.project, &.{ first, report, first, report }, 1, "duplicate_or_empty_workspace_set");
    _ = try h.both("noncanonical", h.project, &.{ stage ++ "/../a stage/first.storage-layout.json", report }, 1, null);
    _ = try h.both("wrong-report-name", h.project, &.{ first, stage ++ "/report.json" }, 1, null);
    const report_path = try c.join(&.{ h.project, report });
    for ([_]S{ "duplicate-action", "missing-action", "totals", "binding", "wrong-action", "eligibility" }, 0..) |test_name, i| {
        var document = try c.load(report_path);
        const actions = try j.arr(document, "actions");
        switch (i) {
            0 => try u.put(c.a, &actions[1], "path", u.s(root ++ "/first")),
            1 => try u.put(c.a, &actions[0], "path", u.s("not-this-root")),
            2 => try u.put(c.a, &document, "reclaimed_allocated_file_bytes", u.n(sum - 1)),
            3 => try u.put(c.a, &(try j.arr(actions[0], "retained"))[0], "sha256", u.s("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")),
            4 => try u.put(c.a, &actions[0], "producer", u.s(second)),
            5 => try u.put(c.a, &document, "current_integrity_verified", .{ .bool = false }),
            else => unreachable,
        }
        try h.json(report, document);
        const reasons = [_]?S{ null, null, "report_totals", "layout_not_bound", "ineligible_action", "ineligible_report" };
        _ = try h.both(test_name, h.project, &pair, 1, reasons[i]);
        try h.initFixture();
    }
    try h.json(first, .{ .schema = "zllvm-storage-workspace-v1", .evidence_root = stage, .key = "first", .temporary_root = root ++ "/second" });
    _ = try h.both("layout-scope", h.project, &pair, 1, "layout_scope");
    try h.initFixture();
    const line = "{\"phase\":\"removed\",\"action\":0,\"reclaimed_file_bytes\":9007199254740993}\n";
    const journal_cases = [_]struct { name: S, bytes: S, status: u8 }{
        .{ .name = "journal-empty", .bytes = "", .status = 1 },
        .{ .name = "journal-parse", .bytes = "{", .status = 2 },
        .{ .name = "journal-duplicate", .bytes = line ++ line, .status = 1 },
        .{ .name = "journal-bytes", .bytes = "{\"phase\":\"removed\",\"action\":0,\"reclaimed_file_bytes\":9007199254740992}\n", .status = 1 },
    };
    for (journal_cases) |bad| {
        try h.write(journal, bad.bytes);
        _ = try h.both(bad.name, h.project, &pair, bad.status, if (bad.status == 1) "removal_journal_mismatch" else null);
    }
    try h.initFixture();
    const parent = try c.join(&.{ h.project, root });
    const leaf = try c.join(&.{ parent, "first" });
    try c.mkdir(leaf);
    _ = try h.both("present", h.project, &pair, 1, null);
    try cwd.deleteDir(c.io, leaf);
    try cwd.symLink(c.io, "missing", leaf, .{});
    {
        defer cwd.deleteFile(c.io, leaf) catch {};
        _ = try h.both("dangling-root", h.project, &pair, 1, null);
    }
    {
        const dir = try cwd.openDir(c.io, parent, .{ .iterate = true });
        defer dir.close(c.io);
        try dir.setPermissions(c.io, .fromMode(0));
        defer dir.setPermissions(c.io, .fromMode(0o755)) catch {};
        _ = try h.both("inaccessible-ancestor", h.project, &pair, 1, null);
    }
    try cwd.deleteDir(c.io, parent);
    try cwd.symLink(c.io, "missing", parent, .{});
    {
        defer cwd.deleteFile(c.io, parent) catch {};
        _ = try h.both("dangling-ancestor", h.project, &pair, 1, null);
    }
    const layout = try c.join(&.{ h.project, first });
    const original = try c.join(&.{ h.tmp, "original-layout" });
    try cwd.rename(layout, cwd, original, c.io);
    try cwd.symLink(c.io, original, layout, .{});
    {
        defer cwd.deleteFile(c.io, layout) catch {};
        _ = try h.both("aliased-layout", h.project, &pair, 1, null);
    }
    try cwd.rename(original, cwd, layout, c.io);
    try c.env.put("ZIG_FILE_AUDIT", try std.process.executablePathAlloc(c.io, c.a));
    try c.env.put("PAIR_FIXTURE_AUDIT", "fail");
    _ = try h.both("audit-exit", h.project, &pair, 37, "fixture-audit-failure");
    try c.env.put("PAIR_FIXTURE_AUDIT", "mutate");
    _ = try h.both("changed-evidence", h.project, &pair, 1, null);
    try c.writeJson(try c.join(&.{ h.out, "pair-qualification.json" }), .{
        .status = "passed",
        .reference = old,
        .cases = h.count,
        .g3_action = 29,
        .g3_bytes = 92_864_512,
        .synthetic_total = sum,
    });
}

fn auditProbe(c: *u.Context, args: []const S) !void {
    const mode = c.env.get("PAIR_FIXTURE_AUDIT") orelse return error.UnexpectedAuditInvocation;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    if (!std.mem.eql(u8, try cwd.realPathFileAlloc(c.io, ".", c.a), try c.join(&.{ tmp, "private project" })))
        return error.ExpectedPrivateFixture;
    if (std.mem.eql(u8, mode, "fail")) {
        try std.Io.File.stderr().writeStreamingAll(c.io, "fixture-audit-failure\n");
        std.process.exit(37);
    }
    if (std.mem.eql(u8, args[2], stage)) {
        const marker = try c.join(&.{ tmp, "audit-count" });
        if (std.mem.eql(u8, try c.read(marker), "first")) {
            try c.write(marker, "second");
        } else {
            const before = try cwd.readFileAlloc(c.io, first, c.a, .unlimited);
            try c.write(first, try std.mem.concat(c.a, u8, &.{ before, "\n" }));
        }
    }
    const argv = try c.a.dupe(S, args);
    argv[0] = "zig-file-audit";
    var child = try std.process.spawn(c.io, .{ .argv = argv });
    defer child.kill(c.io);
    if (!(try child.wait(c.io)).success()) return error.AuditProbeFailed;
}

pub fn main(init: std.process.Init) !void {
    var c = try u.Context.init(init);
    const args = try init.minimal.args.toSlice(c.a);
    if (args.len > 1 and std.mem.eql(u8, args[1], "scan")) return auditProbe(&c, args);
    const out = c.env.get("ZLLVM_RUN_ROOT") orelse return error.ManagedStageRequired;
    const tmp = c.env.get("ZLLVM_TEMP_ROOT") orelse return error.ManagedStageRequired;
    var h = Harness{
        .c = &c,
        .out = out,
        .tmp = tmp,
        .project = try c.join(&.{ tmp, "private project" }),
        .bash = try c.join(&.{ tmp, "reference/verify" }),
        .native = try c.join(&.{ c.root, Rules ++ "verify" }),
        .runner = Runner.init(&c, out),
    };
    qualify(&h) catch |err| {
        if (c.diagnostic) |message| std.log.err("{s}", .{message});
        return err;
    };
}
