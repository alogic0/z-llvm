//! Fixed-layout, source-bound relink of the historical x86-64 verifier.
const std = @import("std");
const u = @import("common.zig");
const elf = @import("provider_switch_elf.zig");
const files = @import("provider_switch_files.zig");
const store = @import("../zllvm_artifact_store/store.zig");

const Text = []const u8;
const Sha256 = std.crypto.hash.sha2.Sha256;
const function_name = "codegen.x86_64.verify.hasLabel";
const equality_name = "mem.eql__func_23";
const executable_hash = "d46b1859b93ddf02e44285ddca981fbf255b22889bf2b47c888a4c84305a8f7c";
const original_object_hash = "0463d4519456f130a32510da0f6d7e51b3b7ac696f4325b93a0d601b1a5a8236";
const entry = 0x2b5ca72;
const equality_entry = 0x32e3563;
const span = 20939;
const roles = .{ "historical", "baseline", "candidate" };

fn ByRole(comptime T: type) type {
    return struct { historical: T, baseline: T, candidate: T };
}

const Pin = struct { path: Text, sha256: Text };
const ObjectPin = struct { path: Text, sha256: Text, symbol: Text, callee: Text };
const Inputs = struct {
    schema: Text,
    source_ir: Pin,
    source_binding: Pin,
    baseline_object: ObjectPin,
    candidate_object: ObjectPin,
};

const ObjectInfo = struct {
    object_sha256: Text,
    function: elf.Function,
    external_call: Text,
    relocation_offset: usize,
    relocation_type: Text = "R_X86_64_PLT32",
    addend: i64 = -4,
    raw_sha256: Text,
};

const Preparation = struct {
    historical_executable: Text = executable_hash,
    historical_object: Text = original_object_hash,
    destination: elf.Function,
    historical_callee: elf.Function,
    objects: ByRole(ObjectInfo),
    historical_incoming: []const elf.Incoming,
};

const Bound = struct {
    out: Text,
    work: Text,
    inputs: Inputs,
    executable: Text,
    raw: ByRole(Text),
    preparation: Preparation,
};

fn same(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

fn required(c: *u.Context, key: Text) !Text {
    return c.env.get(key) orelse c.fail("missing environment variable {s}", .{key});
}

fn checked(c: *u.Context, path: Text, expected: Text) !Text {
    const data = try files.read(c, path);
    if (!same(try u.digestBytes(c.a, data), expected)) return c.fail("SHA-256 mismatch for {s}", .{path});
    return data;
}

fn fromObject(c: *u.Context, pin: ObjectPin) !elf.Record {
    const suffix = ".hasLabel";
    if (!same(pin.symbol, "hasLabel") and
        !(pin.symbol.len > suffix.len and std.mem.endsWith(u8, pin.symbol, suffix) and std.mem.indexOfScalar(u8, pin.symbol, '\n') == null))
        return error.UnexpectedVerifierSymbol;
    const prefix = "mem.eql__func_";
    if (!std.mem.startsWith(u8, pin.callee, prefix) or pin.callee.len == prefix.len) return error.UnexpectedEqualityTarget;
    for (pin.callee[prefix.len..]) |b| if (!std.ascii.isDigit(b)) return error.UnexpectedEqualityTarget;

    const object = try elf.Elf.init(c.gpa, try checked(c, pin.path, pin.sha256), .relocatable);
    defer object.deinit(c.gpa);
    return object.record(c.a, pin.symbol, pin.callee);
}

fn info(c: *u.Context, pin: ObjectPin, record: elf.Record) !ObjectInfo {
    return .{
        .object_sha256 = pin.sha256,
        .function = record.function,
        .external_call = pin.callee,
        .relocation_offset = record.relocation_offset,
        .raw_sha256 = try u.digestBytes(c.a, record.raw),
    };
}

// Both phases reconstruct this from the original files. No addresses, offsets or
// raw instructions from the unfrozen linker scratch can become trusted inputs.
fn bind(c: *u.Context) !Bound {
    const out = try required(c, "ZLLVM_RUN_ROOT");
    const work = try required(c, "ZLLVM_TEMP_ROOT");
    const inputs = try files.load(c, Inputs, try c.join(&.{ out, "inputs.json" }), try required(c, "SWITCH_RANGE_INPUTS_SHA256"));
    if (!same(inputs.schema, "zllvm-provider-switch-range-inputs-v1")) return error.InputSchema;
    _ = try checked(c, inputs.source_ir.path, inputs.source_ir.sha256);
    _ = try checked(c, inputs.source_binding.path, inputs.source_binding.sha256);

    const executable = try checked(c, try required(c, "SWITCH_ARCHIVED_PROVIDER"), executable_hash);
    const archive = try elf.Elf.init(c.gpa, executable, .executable);
    defer archive.deinit(c.gpa);
    const dest = try archive.function(function_name);
    const target = try archive.function(equality_name);
    if (dest.address != entry or dest.size != span or target.address != equality_entry) return error.HistoricalFunctionsChanged;

    const original_pin: ObjectPin = .{ .path = try required(c, "SWITCH_ARCHIVED_OBJECT"), .sha256 = original_object_hash, .symbol = function_name, .callee = equality_name };
    const historical = try fromObject(c, original_pin);
    if (historical.function.address != 0x18cb0e2 or historical.function.size != span or historical.relocation_offset != 0x230 or historical.incoming.len == 0)
        return error.HistoricalObjectChanged;
    const baseline = try fromObject(c, inputs.baseline_object);
    if (!same(historical.raw, baseline.raw) or baseline.relocation_offset != historical.relocation_offset)
        return error.BaselineReproductionFailed;
    const candidate = try fromObject(c, inputs.candidate_object);
    if (candidate.raw.len >= span) return error.CandidateDidNotShrink;
    return .{
        .out = out,
        .work = work,
        .inputs = inputs,
        .executable = executable,
        .raw = .{ .historical = historical.raw, .baseline = baseline.raw, .candidate = candidate.raw },
        .preparation = .{
            .destination = dest,
            .historical_callee = target,
            .historical_incoming = historical.incoming,
            .objects = .{
                .historical = try info(c, original_pin, historical),
                .baseline = try info(c, inputs.baseline_object, baseline),
                .candidate = try info(c, inputs.candidate_object, candidate),
            },
        },
    };
}

pub fn prepare(c: *u.Context) !void {
    const bound = try bind(c);
    const script = try c.fmt("SECTIONS {{ . = {d}; .text : {{ *(.text) }} }}\narchived_equality = {d};\n", .{ entry, equality_entry });
    try u.files.writeAtomic(c.io, .{ .path = try c.join(&.{ bound.work, "link/fixed.ld" }), .replace = true }, &.{script});
    inline for (roles) |role| {
        const assembly = try c.fmt(
            ".text\n.globl bounded_verifier\n.type bounded_verifier,@function\nbounded_verifier:\n" ++
                ".incbin \"{s}.text\"\n.reloc bounded_verifier+{d},R_X86_64_PLT32,archived_equality-4\n" ++
                ".size bounded_verifier,.-bounded_verifier\n",
            .{ role, @field(bound.preparation.objects, role).relocation_offset },
        );
        try u.files.writeAtomic(c.io, .{ .path = try c.join(&.{ bound.out, "link", role ++ ".text" }), .replace = true }, &.{@field(bound.raw, role)});
        try u.files.writeAtomic(c.io, .{ .path = try c.join(&.{ bound.work, "link", role ++ ".s" }), .replace = true }, &.{assembly});
    }
    try c.writeJson(try c.join(&.{ bound.out, "link/preparation.json" }), bound.preparation);
}

const LinkedInfo = struct { linked_bytes: usize, linked_sha256: Text };

fn linkedText(c: *u.Context, bound: Bound, comptime role: Text) !Text {
    const raw = @field(bound.raw, role);
    if (!same(raw, try files.read(c, try c.join(&.{ bound.out, "link", role ++ ".text" })))) return error.PreparedTextChanged;
    const linked = try files.read(c, try c.join(&.{ bound.out, "link", role ++ ".linked" }));
    const off = @field(bound.preparation.objects, role).relocation_offset;
    // AMD64 R_X86_64_PLT32 with the direct callee at S and addend -4.
    const displacement: i32 = @intCast(equality_entry - 4 - entry - @as(i64, @intCast(off)));
    if (linked.len != raw.len or !same(linked[0..off], raw[0..off]) or
        std.mem.readInt(i32, linked[off..][0..4], .little) != displacement or
        !same(linked[off + 4 ..], raw[off + 4 ..])) return error.LinkerResultMismatch;
    return linked;
}

// Read from the staged executable independently of the write path, comparing
// every byte to its intended source and recording the resulting identity.
fn verifyStaged(c: *u.Context, file: std.Io.File, parts: [3]Text) !Text {
    var hash = Sha256.init(.{});
    var buffer: [65536]u8 = undefined;
    var offset: u64 = 0;
    for (parts) |part| {
        var remaining = part;
        while (remaining.len != 0) {
            const block = buffer[0..@min(remaining.len, buffer.len)];
            if (try file.readPositionalAll(c.io, block, offset) != block.len or !same(block, remaining[0..block.len]))
                return error.StagedExecutableMismatch;
            hash.update(block);
            offset += block.len;
            remaining = remaining[block.len..];
        }
    }
    if ((try file.stat(c.io)).size != offset) return error.StagedExecutableMismatch;
    return c.a.dupe(u8, &std.fmt.bytesToHex(hash.finalResult(), .lower));
}

fn rollback(io: std.Io, parent: std.Io.Dir, name: Text, inode: std.Io.File.INode) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    const current = parent.statFile(io, name, .{ .follow_symlinks = false }) catch return;
    if (current.kind == .file and current.inode == inode) parent.deleteFile(io, name) catch {};
}

pub fn finish(c: *u.Context) !void {
    const bound = try bind(c);
    const prepared = try files.load(c, u.Value, try c.join(&.{ bound.out, "link/preparation.json" }), null);
    if (!u.json.eql(prepared, try u.toValue(c.a, bound.preparation))) return error.PreparationChanged;

    const start: usize = @intCast(bound.preparation.destination.file_offset);
    const prefix = bound.executable[0..start];
    const old = bound.executable[start..][0..span];
    const suffix = bound.executable[start + span ..];
    var linked: ByRole(LinkedInfo) = undefined;
    var replacement: [span]u8 = @splat(0xcc);
    inline for (roles) |role| {
        const bytes = try linkedText(c, bound, role);
        @field(linked, role) = .{ .linked_bytes = bytes.len, .linked_sha256 = try u.digestBytes(c.a, bytes) };
        if (comptime same(role, "candidate")) {
            @memcpy(replacement[0..bytes.len], bytes);
        } else if (!same(bytes, old)) return error.InstalledBaselineMismatch;
    }

    const destination = try required(c, "SWITCH_CANDIDATE_PROVIDER");
    const parent_path = std.fs.path.dirname(destination) orelse return error.CandidateOutsideWorkspace;
    const work = try std.Io.Dir.cwd().realPathFileAlloc(c.io, bound.work, c.a);
    var parent = try store.openDirectory(c.io, parent_path, false);
    defer parent.close(c.io);
    var directory_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const directory = directory_buffer[0..try parent.realPath(c.io, &directory_buffer)];
    if (!u.isWithin(work, directory)) return error.CandidateOutsideWorkspace;
    const name = std.fs.path.basename(destination);
    if (name.len == 0 or same(name, ".") or same(name, "..")) return error.InvalidCandidatePath;
    // The named fallback for File.Atomic can be write-only. Explicitly open
    // a private read/write staging file so verification works on that filesystem too.
    var staged_name: [32]u8 = undefined;
    const candidate = while (true) {
        var nonce: [16]u8 = undefined;
        c.io.random(&nonce);
        staged_name = std.fmt.bytesToHex(nonce, .lower);
        if (same(&staged_name, name)) continue;
        break parent.createFile(c.io, &staged_name, .{
            .read = true,
            .exclusive = true,
            .permissions = .fromMode(0o600),
        }) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
    };
    defer candidate.close(c.io);
    const inode = (candidate.stat(c.io) catch |err| {
        const protection = c.io.swapCancelProtection(.blocked);
        defer _ = c.io.swapCancelProtection(protection);
        parent.deleteFile(c.io, &staged_name) catch {};
        return err;
    }).inode;
    var staged = true;
    defer if (staged) rollback(c.io, parent, &staged_name, inode);
    const parts: [3]Text = .{ prefix, &replacement, suffix };
    for (parts) |part| try candidate.writeStreamingAll(c.io, part);
    const candidate_hash = try verifyStaged(c, candidate, parts);
    try candidate.setPermissions(c.io, .fromMode(0o755));
    try candidate.sync(c.io);

    var changed: usize = 0;
    for (old, replacement) |before, after| changed += @intFromBool(before != after);
    const proof = .{
        .outcome = "verified",
        .baseline_executable_sha256 = executable_hash,
        .candidate_executable_sha256 = candidate_hash,
        .size_bytes = bound.executable.len,
        .source_ir_sha256 = bound.inputs.source_ir.sha256,
        .source_binding_sha256 = bound.inputs.source_binding.sha256,
        .historical_symbol = bound.preparation.destination,
        .roles = linked,
        .identical_prefix_bytes = prefix.len,
        .identical_suffix_bytes = suffix.len,
        .identical_prefix_sha256 = try u.digestBytes(c.a, prefix),
        .identical_suffix_sha256 = try u.digestBytes(c.a, suffix),
        .changed_bytes = changed,
        .padding_byte = 204,
        .tail_padding_bytes = span - linked.candidate.linked_bytes,
        .scope = "fixed-layout private executable; archived symbol size and metadata retained",
    };
    try parent.renamePreserve(&staged_name, parent, name, c.io);
    staged = false;
    errdefer rollback(c.io, parent, name, inode);
    try u.json.writeAtomic(c.gpa, c.io, .{ .path = try c.join(&.{ bound.out, "link/proof.json" }), .replace = false }, proof);
}
