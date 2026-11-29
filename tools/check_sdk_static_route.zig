//! Audit a Linux strace of one ordinary installed SDK static musl build.
//! Capture execve/execveat, open/openat/openat2/creat, chdir/fchdir and exit_group
//! with -f -qq -yy. Entries are bound by PID and dependency pathname, not
//! by adjacent lines in a parallel log. This reader does not run a compiler.
//!
//! Usage: check_sdk_static_route verify TRACE SDK BUILD ROSTER MEMBERS LOADERS LINK_LOG.
//! ROSTER contains one musl/... source per line in reference archive order; MEMBERS
//! is the achieved ar tP listing. LOADERS contains executable basename, tab, and
//! canonical library path from the installed tool's loader dependency listing.
//! LINK_LOG contains the original verbose linker commands. The project mode emits
//! a partial inventory of an earlier trace with the terminal checks disabled.
const std = @import("std");
const A = std.mem.Allocator;
const Text = []const u8;
const Strings = std.StringHashMapUnmanaged(void);
const eq = std.mem.eql;
const starts = std.mem.startsWith;
const ends = std.mem.endsWith;
const trim = std.mem.trim;
const cwd = std.Io.Dir.cwd();

fn same(a: Text, b: Text) bool {
    return eq(u8, a, b);
}
fn inside(path: Text, root: Text) bool {
    return same(path, root) or (path.len > root.len and starts(u8, path, root) and path[root.len] == '/');
}
fn has(args: []const Text, flag: Text) bool {
    for (args) |s| if (same(s, flag)) return true;
    return false;
}
fn argAfter(args: []const Text, flag: Text) ?Text {
    for (args, 0..) |s, i| if (same(s, flag) and i + 1 < args.len) return args[i + 1];
    return null;
}
fn takeQ(a: A, rest: *Text) !Text {
    if (rest.len == 0 or rest.*[0] != '"') return error.ExpectedQuotedPath;
    const s = rest.*;
    var v: std.ArrayList(u8) = .empty;
    var mark: usize = 1;
    var i: usize = 1;
    while (i < s.len) : (i += 1) {
        if (s[i] == '"') {
            rest.* = s[i + 1 ..];
            if (starts(u8, rest.*, "...")) return error.TruncatedPath;
            if (mark == 1) return s[1..i];
            try v.appendSlice(a, s[mark..i]);
            return v.items;
        }
        if (s[i] != '\\') continue;
        try v.appendSlice(a, s[mark..i]);
        i += 1;
        if (i == s.len) return error.BadEscape;
        if (s[i] >= '0' and s[i] <= '7') {
            const first = i;
            while (i + 1 < s.len and i - first < 2 and s[i + 1] >= '0' and s[i + 1] <= '7') i += 1;
            try v.append(a, try std.fmt.parseInt(u8, s[first .. i + 1], 8));
        } else {
            try v.append(a, switch (s[i]) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                'b' => 8,
                'f' => 12,
                'v' => 11,
                'a' => 7,
                '\\', '"' => s[i],
                else => return error.BadEscape,
            });
        }
        mark = i + 1;
    }
    return error.UnterminatedString;
}

const Role = enum { zig, @"aro-llvm", z_llvm, as };
const Proc = struct { role: Role, pid: u32, argv: []const Text, input: Text = "", output: Text = "", opened: bool = false, touched_build_inputs: bool = false, exit_ok: bool = false };
const Host = struct { path: Text, count: u64 = 0, pid: u32, loader: bool, metadata: bool, unexplained: u64 = 0 };
const Row = struct { source: Text, frontend: u32, provider: u32, assembler: ?u32, function_sections: bool, data_sections: bool, optimization: Text };
const Reader = struct {
    a: A,
    sdk: Text,
    work: Text,
    strict: bool,
    driver_exit: u8 = 0,
    w: *std.Io.Writer,
    pending: std.AutoHashMapUnmanaged(u32, Text) = .empty,
    procs: std.AutoHashMapUnmanaged(u32, Proc) = .empty,
    opens: Strings = .empty,
    external_classes: std.StringHashMapUnmanaged(u64) = .empty,
    host_abi_probes: std.AutoHashMapUnmanaged(u32, void) = .empty,
    loaders: Strings = .empty,
    external: std.StringHashMapUnmanaged(Host) = .empty,
    assembler: std.StringHashMapUnmanaged(u32) = .empty,
    provider: std.StringHashMapUnmanaged(u32) = .empty,
    failed_opens: u64 = 0,
    missing_fd_path: u64 = 0,
    resumed: u64 = 0,
    attempts: u64 = 0,
    open_total: u64 = 0,
    fn json(self: *Reader, x: anytype) !void {
        try std.json.Stringify.value(x, .{}, self.w);
        try self.w.writeByte('\n');
    }
    fn put(self: *Reader, s: *Strings, key: Text) !void {
        const entry = try s.getOrPut(self.a, key);
        if (!entry.found_existing) entry.key_ptr.* = try self.a.dupe(u8, key);
    }
    fn resolve(self: *Reader, a: A, s: Text) !Text {
        return std.fs.path.resolvePosix(a, &.{ self.work, s });
    }
    fn read(self: *Reader, a: A, line: Text) !void {
        const sp = std.mem.indexOfAny(u8, line, " \t") orelse return error.MissingPid;
        const pid = try std.fmt.parseInt(u32, line[0..sp], 10);
        var body = std.mem.trimStart(u8, line[sp..], " \t");
        if (ends(u8, body, "<unfinished ...>")) {
            if (self.pending.contains(pid)) return error.DuplicateUnfinished;
            try self.pending.put(self.a, pid, try self.a.dupe(u8, body[0 .. body.len - "<unfinished ...>".len]));
            return;
        }
        if (starts(u8, body, "<... ")) {
            const close = std.mem.indexOf(u8, body, " resumed>") orelse return error.BadResumption;
            const old = self.pending.fetchRemove(pid) orelse return error.OrphanResumption;
            if (old.value.len <= close - 5 or !starts(u8, old.value, body[5..close]) or old.value[close - 5] != '(') return error.MismatchedResumption;
            body = try std.mem.concat(a, u8, &.{ old.value, body[close + " resumed>".len ..] });
            self.a.free(old.value);
            self.resumed += 1;
        }
        if (starts(u8, body, "--- ") or starts(u8, body, "+++ ")) {
            if (starts(u8, body, "+++ killed")) return error.KilledProcess;
            return;
        }
        const endname = std.mem.indexOfScalar(u8, body, '(') orelse return error.MissingSyscallName;
        const name = body[0..endname];
        const end = std.mem.lastIndexOf(u8, body, " = ") orelse return error.MissingSyscallResult;
        const invocation = std.mem.trimEnd(u8, body[0..end], " ");
        if (!ends(u8, invocation, ")")) return error.IncompleteSyscall;
        const result = trim(u8, body[end + 3 ..], " ");
        var params = invocation[endname + 1 .. invocation.len - 1];
        if (same(name, "execve") or same(name, "execveat")) {
            if (same(name, "execveat")) return error.UnexpectedExecveat;
            if (!same(result, "0")) return error.FailedExec;
            return self.exec(a, pid, params);
        }
        if (same(name, "exit_group")) {
            if (self.procs.getPtr(pid)) |p| {
                const expected: u8 = if (p.role == .zig) self.driver_exit else 0;
                if ((std.fmt.parseInt(u8, params, 10) catch return error.InvalidExit) != expected or p.exit_ok) return error.UnsuccessfulOrDuplicateExit;
                p.exit_ok = true;
                if (p.role == .zig) try self.json(.{ .event = "driver_exit", .pid = pid, .status = expected });
            }
            return;
        }
        if (same(name, "chdir") or same(name, "fchdir")) {
            if (same(result, "0")) try self.json(.{ .event = "chdir", .pid = pid, .args = params });
            return;
        }
        const at = same(name, "openat") or same(name, "openat2");
        if (!at and !same(name, "open") and !same(name, "creat")) return error.UnexpectedSyscall;
        if (at) {
            const comma = std.mem.indexOf(u8, params, ", ") orelse return error.MissingOpenPath;
            params = params[comma + 2 ..];
        }
        const given = try takeQ(a, &params);
        if (starts(u8, result, "-1 ") or starts(u8, result, "?")) {
            self.failed_opens += 1;
            return;
        }
        const fd_end = std.mem.indexOfScalar(u8, result, '<') orelse {
            self.missing_fd_path += 1;
            if (self.strict) return error.OpenWithoutResolvedDescriptor;
            return;
        };
        _ = try std.fmt.parseInt(u32, result[0..fd_end], 10);
        if (!ends(u8, result, ">")) return error.MalformedDescriptor;
        const path = result[fd_end + 1 .. result.len - 1];
        self.open_total += 1;
        if (self.procs.getPtr(pid)) |p| if (p.input.len != 0 and same(path, p.input)) {
            p.opened = true;
        };
        if (inside(path, self.sdk) or inside(path, self.work)) {
            try self.put(&self.opens, path);
            if (self.procs.getPtr(pid)) |p| p.touched_build_inputs = true;
            return;
        }
        const entry = try self.external.getOrPut(self.a, path);
        const role = if (self.procs.get(pid)) |p| @tagName(p.role) else "worker";
        const role_path = try std.fmt.allocPrint(a, "{s}\t{s}", .{ role, path });
        const readonly = std.mem.indexOf(u8, params, "O_RDONLY") != null and std.mem.indexOf(u8, params, "O_CREAT") == null;
        const first = if (self.procs.get(pid)) |p| !p.touched_build_inputs else false;
        const loader = self.loaders.contains(role_path) and first and readonly;
        if (same(path, "/usr/bin/env") and readonly) try self.host_abi_probes.put(self.a, pid, {});
        const host_abi = self.host_abi_probes.contains(pid) and readonly and
            (same(path, "/usr/bin/env") or same(path, "/usr/lib/x86_64-linux-gnu/libc.so.6") or
                ((same(path, "/usr/lib64") or same(path, "/usr/lib/x86_64-linux-gnu")) and std.mem.indexOf(u8, params, "O_DIRECTORY") != null));
        const locale_tables = same(role, "as") and readonly and
            ((same(path, "/etc/locale.alias") and same(given, "/usr/share/locale/locale.alias")) or
                same(path, "/usr/lib/x86_64-linux-gnu/gconv/gconv-modules.cache"));
        const class_metadata = metadata(path) or host_abi or locale_tables;
        const class = try std.fmt.allocPrint(a, "{s}\t{s}\t{s}\t{s}", .{ role, if (first) "startup" else "active", path, params });
        const observed = try self.external_classes.getOrPut(self.a, class);
        if (!observed.found_existing) {
            observed.key_ptr.* = try self.a.dupe(u8, class);
            observed.value_ptr.* = 0;
            try self.json(.{ .event = "external_class", .pid = pid, .role = role, .before_build_input = first, .path = path, .flags = params, .listed_dependency = loader, .host_abi_probe = host_abi });
        }
        observed.value_ptr.* += 1;
        if (!entry.found_existing) {
            const key = try self.a.dupe(u8, path);
            entry.key_ptr.* = key;
            entry.value_ptr.* = .{ .path = key, .pid = pid, .loader = loader, .metadata = class_metadata };
            try self.json(.{ .event = "first_external_open", .pid = pid, .path = path, .requested = given, .flags = params, .loader = entry.value_ptr.loader, .metadata = entry.value_ptr.metadata });
        }
        entry.value_ptr.loader = entry.value_ptr.loader or loader;
        entry.value_ptr.metadata = entry.value_ptr.metadata or class_metadata;
        if (!loader and !class_metadata) entry.value_ptr.unexplained += 1;
        entry.value_ptr.count += 1;
    }
    fn exec(self: *Reader, a: A, pid: u32, params: Text) !void {
        var rest = params;
        const exe = try takeQ(a, &rest);
        if (!starts(u8, rest, ", [")) return error.MissingArgv;
        rest = rest[3..];
        var args: std.ArrayList(Text) = .empty;
        while (!starts(u8, rest, "]")) {
            const arg = try takeQ(a, &rest);
            try args.append(self.a, try self.a.dupe(u8, arg));
            if (starts(u8, rest, ", ")) rest = rest[2..] else if (!starts(u8, rest, "]")) return error.TruncatedArgv;
        }
        const bin = try std.fs.path.join(a, &.{ self.sdk, "bin" });
        if (!same(std.fs.path.dirname(exe) orelse "", bin) or args.items.len == 0 or !same(args.items[0], exe)) {
            std.debug.print("unqualified executable: {s}\n", .{exe});
            return error.UnqualifiedExecutable;
        }
        const role = std.meta.stringToEnum(Role, std.fs.path.basename(exe)) orelse return error.UnqualifiedExecutable;
        const argv = args.items;
        var p: Proc = .{ .role = role, .pid = pid, .argv = argv };
        if (role != .zig) {
            if (argv.len < 2) return error.EmptyArguments;
            p.input = try self.resolve(self.a, argv[argv.len - 1]);
            if (argAfter(argv, "-o")) |out| p.output = try self.resolve(self.a, out);
            if (role == .z_llvm or role == .as) {
                const m = if (role == .as) &self.assembler else &self.provider;
                if (m.contains(p.input)) return error.RepeatedProviderOrAssemblerInput;
                try m.put(self.a, p.input, pid);
            }
        }
        if (self.procs.contains(pid)) return error.UnexpectedExecReplacement;
        try self.procs.put(self.a, pid, p);
        self.attempts += 1;
        try self.json(.{ .event = "exec", .pid = pid, .role = role, .argv = argv });
    }
};
fn metadata(path: Text) bool {
    const exact = [_]Text{ "/proc/cpuinfo", "/proc/meminfo", "/proc/self/auxv", "/dev/null", "/dev/urandom", "/etc/ld.so.cache", "/etc/localtime" };
    if (has(&exact, path) or starts(u8, path, "/dev/null<char ") or starts(u8, path, "/dev/urandom<char ")) return true;
    if (inside(path, "/proc")) {
        var fields = std.mem.tokenizeScalar(u8, path, '/');
        _ = fields.next();
        _ = std.fmt.parseInt(u32, fields.next() orelse "", 10) catch return false;
        const item = fields.next() orelse return false;
        return has(&.{ "auxv", "maps", "status", "stat" }, item) and fields.next() == null;
    }
    return inside(path, "/sys/devices/system/cpu") or inside(path, "/usr/share/zoneinfo") or inside(path, "/usr/lib/locale") or inside(path, "/usr/share/locale");
}

fn lines(init: std.process.Init, path: Text) !std.mem.TokenIterator(u8, .scalar) {
    return std.mem.tokenizeScalar(u8, try cwd.readFileAlloc(init.io, path, init.arena.allocator(), .limited(32 << 20)), '\n');
}
fn flagPaths(r: *Reader, args: []const Text) !void {
    for (args, 0..) |arg, i| {
        const flags = [_]Text{ "-I", "-L", "-isystem", "-idirafter", "-iquote", "-include", "--zig-builtin-include", "--zig-system-include", "--sysroot" };
        for (flags) |flag| {
            const path = if (same(arg, flag)) (if (i + 1 < args.len) args[i + 1] else return error.MissingSearchDirectory) else if ((same(flag, "-I") or same(flag, "-L")) and starts(u8, arg, flag)) arg[flag.len..] else if (starts(u8, arg, flag) and arg.len > flag.len and arg[flag.len] == '=') arg[flag.len + 1 ..] else continue;
            const rooted = try r.resolve(r.a, path);
            if (!inside(rooted, r.sdk) and !inside(rooted, r.work)) return error.ExternalSearchDirectory;
        }
    }
}

const Counts = struct { zig: u32 = 0, aro: u32 = 0, provider: u32 = 0, assembler: u32 = 0, c: u32 = 0, asm_source: u32 = 0, startup_c: u32 = 0, startup_asm: u32 = 0, user_c: u32 = 0, members: u32 = 0 };

fn audit(init: std.process.Init, r: *Reader, names: Text, archive: Text, link_inputs: Text) !void {
    var counts: Counts = .{};
    var units: Strings = .empty;
    var used: std.AutoHashMapUnmanaged(u32, void) = .empty;
    var members: Strings = .empty;
    var source_order: std.ArrayList(Text) = .empty;
    var roster = try lines(init, names);
    while (roster.next()) |source| {
        if (!starts(u8, source, "musl/") or units.contains(source)) return error.InvalidRoster;
        try units.put(r.a, source, {});
        try source_order.append(r.a, source);
    }
    const musl_parent = try std.fs.path.join(r.a, &.{ r.sdk, "lib/zig/libc" });
    const work_input = try std.fs.path.join(r.a, &.{ r.work, "hello.c" });
    var seen: Strings = .empty;
    var processes = r.procs.valueIterator();
    while (processes.next()) |p| {
        const args = p.argv;
        if (r.strict and !p.exit_ok) {
            std.debug.print("missing child exit: {d} {s}\n", .{ p.pid, args[0] });
            return error.MissingProcessExit;
        }
        try flagPaths(r, args);
        switch (p.role) {
            .zig => {
                counts.zig += 1;
                const expected = [_]Text{ "cc", "-v", "-target", "x86_64-linux-musl", "-static", "hello.c", "-o", "hello" };
                if (args.len != expected.len + 1) return error.UnexpectedDriverArguments;
                for (args[1..], expected) |actual, want| if (!same(actual, want)) return error.UnexpectedDriverArguments;
                continue;
            },
            .@"aro-llvm" => counts.aro += 1,
            .z_llvm => {
                counts.provider += 1;
                continue;
            },
            .as => {
                counts.assembler += 1;
                if (!has(args, "--64") or !has(args, "--noexecstack") or p.output.len == 0 or !inside(p.output, r.work)) return error.UnqualifiedAssembler;
                if (!inside(p.input, musl_parent)) continue;
            },
        }
        const user = same(p.input, work_input);
        const source = if (inside(p.input, musl_parent)) p.input[musl_parent.len + 1 ..] else if (user) "hello.c" else return error.UnexpectedSource;
        const startup = starts(u8, source, "musl/crt/");
        if (!user and !startup and !units.contains(source)) return error.SourceOutsideRoster;
        if (seen.contains(source)) return error.DuplicateSource;
        try seen.put(r.a, source, {});
        if (r.strict and !p.opened) {
            std.debug.print("input not opened by {s} {d}: {s}\n", .{ @tagName(p.role), p.pid, p.input });
            return error.InputOpenMissing;
        }
        if (p.role == .as) {
            if (!ends(u8, source, ".s") and !ends(u8, source, ".S")) return error.InvalidAssemblySource;
            if (startup) counts.startup_asm += 1 else counts.asm_source += 1;
            try used.put(r.a, p.pid, {});
            try r.json(.{ .event = "asm_unit", .source = source, .pid = p.pid, .output = p.output });
            continue;
        }
        if (user) counts.user_c += 1 else if (startup) counts.startup_c += 1 else counts.c += 1;
        if (!same(argAfter(args, "-x") orelse "", "c") or !ends(u8, argAfter(args, "-target") orelse "", "-musl")) return error.UnqualifiedFrontend;
        const ir = p.output;
        if (!ends(u8, ir, ".o.ll") or !inside(ir, r.work)) return error.UnqualifiedFrontendOutput;
        const obj = ir[0 .. ir.len - 3];
        const function_sections = has(args, "-ffunction-sections") and !has(args, "-fno-function-sections");
        const data_sections = has(args, "-fdata-sections") and !has(args, "-fno-data-sections");
        if (!user and (!has(args, "-ffreestanding") or !has(args, "-std=c99") or !has(args, "-fno-builtin") or !function_sections or !data_sections)) return error.MissingMuslCompileFlags;
        const id = r.provider.get(ir) orelse {
            try r.json(.{ .event = "missing_provider", .source = source, .ir = ir });
            if (r.strict) return error.MissingProvider;
            continue;
        };
        const provider = r.procs.get(id).?;
        if (r.strict and !provider.opened) return error.MissingProviderInputOpen;
        try used.put(r.a, id, {});
        for ([_]Text{ "--emit=obj", "--target=x86_64-unknown-linux-musl", "--noexecstack", "--codegen-reachable" }) |arg| if (!has(provider.argv, arg)) return error.UnqualifiedProvider;
        if (function_sections != has(provider.argv, "--function-sections") or data_sections != has(provider.argv, "--data-sections")) return error.SectionsNotPropagated;
        var pass: Text = "";
        for (provider.argv) |arg| if (starts(u8, arg, "--passes=")) {
            pass = arg["--passes=".len..];
        };
        if (user and !same(pass, "verify")) return error.UnqualifiedUserOptimization;
        if (!user and !same(pass, "verify,release-oz,verify") and !same(pass, "verify,release-o3,verify")) return error.UnqualifiedMuslOptimization;
        var assembler: ?u32 = null;
        if (has(provider.argv, "--gnu-assembly")) {
            const assembly = try std.mem.concat(r.a, u8, &.{ obj, ".s" });
            if (r.assembler.get(assembly)) |as_pid| {
                const as = r.procs.get(as_pid).?;
                if (!same(as.output, obj) or (r.strict and !as.opened)) return error.WrongAssemblyProduct;
                try used.put(r.a, as_pid, {});
                assembler = as_pid;
            } else if (r.strict) return error.MissingAssembler;
        }
        try r.json(.{ .event = "c_unit", .row = Row{ .source = source, .frontend = p.pid, .provider = id, .assembler = assembler, .function_sections = function_sections, .data_sections = data_sections, .optimization = pass } });
    }
    var ext = r.external.valueIterator();
    var unknown: usize = 0;
    while (ext.next()) |h| {
        try r.json(.{ .event = "external", .item = h.* });
        if (h.unexplained != 0) unknown += 1;
    }
    var classes = r.external_classes.iterator();
    while (classes.next()) |item| try r.json(.{ .event = "external_count", .class = item.key_ptr.*, .count = item.value_ptr.* });
    var opened = r.opens.keyIterator();
    while (opened.next()) |path| try r.json(.{ .event = "open", .path = path.* });
    if (r.strict) {
        if (counts.zig != 1 or counts.c != 1030 or counts.asm_source != 23 or counts.user_c != 1 or counts.startup_c == 0) return error.IncompleteBuild;
        for (source_order.items) |s| if (!seen.contains(s)) return error.MissingSource;
        if (used.count() != counts.provider + counts.assembler) return error.UnboundProviderOrAssembler;
        var archive_inputs: std.ArrayList(Text) = .empty;
        var build_lines = try lines(init, link_inputs);
        while (build_lines.next()) |command| {
            var words = std.mem.tokenizeAny(u8, command, " \t");
            if (!same(words.next() orelse "", "zig") or !same(words.next() orelse "", "ar") or !same(words.next() orelse "", "-o")) continue;
            if (!same(std.fs.path.basename(words.next() orelse ""), "libc.a")) continue;
            if (archive_inputs.items.len != 0) return error.AmbiguousArchiveCommand;
            while (words.next()) |word| try archive_inputs.append(r.a, word);
        }
        if (archive_inputs.items.len != source_order.items.len) return error.IncompleteArchiveInputs;
        var archive_rows = try lines(init, archive);
        while (archive_rows.next()) |member| {
            if (counts.members >= source_order.items.len) return error.UnexpectedArchiveMember;
            const s = source_order.items[counts.members];
            const input = archive_inputs.items[counts.members];
            if ((!same(member, input) and !same(member, std.fs.path.basename(input))) or members.contains(input))
                return error.ArchiverInputMemberMismatch;
            if (!ends(u8, member, ".o") or !same(std.fs.path.stem(s), std.fs.path.stem(member))) return error.ArchiveOrderOrStem;
            const absolute = try r.resolve(r.a, input);
            if (!inside(absolute, r.work) or !r.opens.contains(absolute)) {
                std.debug.print("unobserved member: {s}\n", .{absolute});
                return error.MemberOpenMissing;
            }
            try members.put(r.a, input, {});
            try r.json(.{ .event = "archive_member", .source = s, .member = member, .path = absolute });
            counts.members += 1;
        }
        if (counts.members != source_order.items.len) return error.IncompleteArchive;
        var links = try lines(init, link_inputs);
        var final = false;
        while (links.next()) |line| {
            var argv: std.ArrayList(Text) = .empty;
            var words = std.mem.tokenizeAny(u8, line, " \t");
            while (words.next()) |word| try argv.append(r.a, word);
            if (!same(argAfter(argv.items, "-o") orelse "", "hello")) continue;
            if (final or !has(argv.items, "-static")) return error.AmbiguousOrNonstaticLink;
            final = true;
            try auditLink(r, argv.items);
        }
        if (!final) return error.MissingFinalLink;
    }
    try r.json(.{ .event = "summary", .complete = r.strict, .counts = counts, .unknown_external = unknown, .successful_opens = r.open_total, .failed_opens = r.failed_opens, .unresolved = r.missing_fd_path, .resumed = r.resumed });
    if (r.strict and unknown != 0) return error.UnexplainedExternalOpen;
}

fn auditLink(r: *Reader, args: []const Text) !void {
    const required = [_]Text{ "hello.o", "crt1.o", "libc.a", "libzigc.a", "libcompiler_rt.a", "libubsan_rt.a" };
    var found: Strings = .empty;
    for (args) |arg| {
        if (starts(u8, arg, "-L")) {
            try r.json(.{ .event = "link_search_directory", .argument = arg });
            continue;
        }
        if (starts(u8, arg, "-l") or starts(u8, arg, "@") or same(arg, "-T") or starts(u8, arg, "--script") or starts(u8, arg, "--dynamic-linker"))
            return error.UnresolvedLibraryOrLinkerScript;
        if (ends(u8, arg, ".o") or ends(u8, arg, ".a") or std.mem.indexOf(u8, arg, ".so") != null) {
            const path = try r.resolve(r.a, arg);
            if (!inside(path, r.work) or !r.opens.contains(path)) return error.UnobservedLinkInput;
            const name = std.fs.path.basename(path);
            if (!has(&required, name) or found.contains(name)) return error.UnexpectedOrDuplicateLinkInput;
            try found.put(r.a, name, {});
            try r.json(.{ .event = "link_input", .path = path });
        }
    }
    if (found.count() != required.len) return error.MissingLinkInput;
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 9 or !has(&.{ "verify", "verify-failed-link", "project" }, args[1])) return error.ExpectedModeTraceSdkWorkSourcesMembersLoadersAndLinkInputs;
    var output_buf: [64 * 1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &output_buf);
    defer stdout.interface.flush() catch {};
    var r = Reader{ .a = a, .sdk = args[3], .work = args[4], .strict = !same(args[1], "project"), .driver_exit = if (same(args[1], "verify-failed-link")) 1 else 0, .w = &stdout.interface };
    var loader_lines = try lines(init, args[7]);
    while (loader_lines.next()) |path| try r.put(&r.loaders, path);
    const file = try cwd.openFile(init.io, args[2], .{});
    defer file.close(init.io);
    const buf = try a.alloc(u8, 1 << 20);
    var in = file.readerStreaming(init.io, buf);
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    var number: usize = 0;
    while (try in.interface.takeDelimiter('\n')) |line| {
        _ = scratch.reset(.retain_capacity);
        number += 1;
        r.read(scratch.allocator(), line) catch |err| {
            std.debug.print("trace line {d}: {s}: {s}\n", .{ number, @errorName(err), line[0..@min(line.len, 500)] });
            return err;
        };
    }
    if (r.pending.count() != 0) return error.UnfinishedTrace;
    try audit(init, &r, args[5], args[6], args[8]);
    try stdout.interface.flush();
}
test "quoted path with embedded tab, octal and trailing metadata" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var rest: Text = "\"dir/\\141\\tb\", flags";
    try std.testing.expectEqualStrings("dir/a\tb", try takeQ(arena.allocator(), &rest));
    try std.testing.expectEqualStrings(", flags", rest);
    rest = "\"cut\"...";
    try std.testing.expectError(error.TruncatedPath, takeQ(arena.allocator(), &rest));
}
test "parallel syscall resumes must match pid and operation, resolved pathname drives open classification" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    var r = Reader{ .a = a, .strict = true, .sdk = "/sdk", .work = "/work", .w = &out.writer };
    try r.read(a, "12 openat(AT_FDCWD</work>, \"fake.h\", O_RDONLY <unfinished ...>");
    try std.testing.expectError(error.OrphanResumption, r.read(a, "13 <... openat resumed>) = 6</usr/include/fake.h>"));
    try r.read(a, "12 <... openat resumed>) = 6</usr/include/fake.h>");
    try std.testing.expect(r.external.contains("/usr/include/fake.h"));
    try std.testing.expect(!r.external.get("/usr/include/fake.h").?.metadata);
    try std.testing.expectError(error.UnqualifiedExecutable, r.read(a, "22 execve(\"/usr/bin/as\", [\"/usr/bin/as\", \"x.s\"], []) = 0"));
    try std.testing.expectError(error.ExternalSearchDirectory, flagPaths(&r, &.{ "-I", "/usr/include" }));
    try std.testing.expectError(error.OpenWithoutResolvedDescriptor, r.read(a, "12 openat(AT_FDCWD, \"empty\", O_RDONLY) = 5"));
}
test "link audit requires all six private inputs with witnessed successful opens" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    var r = Reader{ .a = a, .strict = true, .sdk = "/sdk", .work = "/build", .w = &out.writer };
    const args = [_]Text{ "zig", "ld", "-static", "-o", "hello", "crt1.o", "hello.o", "libc.a", "libcompiler_rt.a", "libzigc.a", "libubsan_rt.a" };
    for (args[5..]) |item| try r.put(&r.opens, try r.resolve(a, item));
    try auditLink(&r, &args);
    try std.testing.expectError(error.MissingLinkInput, auditLink(&r, args[0 .. args.len - 1]));
    var tmp = args;
    tmp[7] = "/usr/lib/libc.a";
    try std.testing.expectError(error.UnobservedLinkInput, auditLink(&r, &tmp));
    tmp[7] = "-lc";
    try std.testing.expectError(error.UnresolvedLibraryOrLinkerScript, auditLink(&r, &tmp));
}

test "a recorded failed link cannot mask a failed compiling child or an unexpected driver outcome" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    var r = Reader{ .a = a, .strict = true, .sdk = "/sdk", .work = "/work", .w = &out.writer, .driver_exit = 1 };
    try r.read(a, "16 execve(\"/sdk/bin/zig\", [\"/sdk/bin/zig\", \"cc\"], []) = 0");
    try r.read(a, "17 execve(\"/sdk/bin/as\", [\"/sdk/bin/as\", \"x.s\"], []) = 0");
    try std.testing.expectError(error.UnsuccessfulOrDuplicateExit, r.read(a, "16 exit_group(0) = ?"));
    try std.testing.expectError(error.UnsuccessfulOrDuplicateExit, r.read(a, "17 exit_group(1) = ?"));
    try r.read(a, "16 exit_group(1) = ?");
    try r.read(a, "17 exit_group(0) = ?");
}
