const std = @import("std");
test "system assembly client request retains exact magic and closes malformed contracts" {
    const forms = @import("inline_asm.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = try std.fmt.allocPrint(arena.allocator(),
        "define i64 @request(i64 %r, i64 %d) {{\nentry:\n %out = call i64 asm sideeffect \"{s}\", \"{s}\"(i64 %r, i64 %d)\n ret i64 %out\n}}\n",
        .{forms.client_request_template, forms.client_request_constraints});
    var module = try ir.Module.parse(std.testing.allocator, text);
    defer module.deinit();
    try module.verify();
    const call = module.functions.items[0].blocks.items[0].instructions.items[0].kind.call;
    try std.testing.expect(forms.classify(call).? == .valgrind_client_request);
    var bad = call;
    bad.inline_asm.?.template = "rolq $$3, %rdi";
    try std.testing.expect(forms.classify(bad) == null);
    bad = call;
    bad.inline_asm.?.constraints = "={rax},{rax},{rdx},~{memory},~{dirflag},~{fpsr},~{flags}";
    try std.testing.expect(forms.classify(bad) == null);
    bad = call;
    bad.inline_asm.?.sideeffect = false;
    try std.testing.expect(forms.classify(bad) == null);
    bad = call;
    bad.tail_kind = "musttail";
    try std.testing.expect(forms.classify(bad) == null);
    const machine = @import("machine.zig");
    var output = machine.MachineFunction.init("magic", .void);
    defer output.deinit(std.testing.allocator);
    try output.instructions.appendSlice(std.testing.allocator, &.{.valgrind_client_request, .ret});
    const bytes = try @import("../../mc/encoding.zig").encodeFunction(std.testing.allocator, output);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualSlices(u8, &.{0x48,0xc1,0xc7,3,0x48,0xc1,0xc7,13,0x48,0xc1,0xc7,61,0x48,0xc1,0xc7,51,0x48,0x87,0xdb,0xc3}, bytes);
    try std.testing.expectEqual(@as(u32,19), @import("../../mc/encoding.zig").instructionSize(.valgrind_client_request));
}
const ir = @import("../../ir.zig");
const asm_forms = @import("inline_asm.zig");
const codegen = @import("../../codegen.zig");
const encoding = @import("../../mc/encoding.zig");

test "optimized facts register snapshot retains annotated pointer inputs and exact machine effects" {
    const a = std.testing.allocator;
    const text = try std.fmt.allocPrint(a, "define void @snapshot(ptr %p) {{\nentry:\n call void asm sideeffect \"{s}\",\"{s}\"(ptr %p)\n ret void\n}}\n", .{ asm_forms.snapshot_template, asm_forms.snapshot_constraints });
    defer a.free(text);
    var module = try ir.Module.parse(a, text);
    defer module.deinit();
    try module.verify();
    const original = module.functions.items[0].blocks.items[0].instructions.items[0].kind.call;
    var baseline = try codegen.x86_64.lowerFunctionWithOptions(a, "x86_64-unknown-linux-gnu", module.functions.items[0], .{ .generic_cfg_selector = true });
    defer baseline.deinit(a);
    const bytes = try encoding.encodeFunction(a, baseline);
    defer a.free(bytes);
    for ([_]?[]const u8{ null, "tail", "notail" }) |hint| for ([_]?[]const u8{ null, "nonnull", "noundef nonnull", "nonnull align 8 dereferenceable(136)" }) |facts| {
        var call = original;
        call.tail_kind = hint;
        call.args.items[0].attrs = facts;
        call.attrs = "#0";
        try std.testing.expect((asm_forms.classify(call) orelse return error.ExpectedAnnotatedSnapshot) == .register_snapshot);
        module.functions.items[0].blocks.items[0].instructions.items[0].kind.call = call;
        var selected = try codegen.x86_64.lowerFunctionWithOptions(a, "x86_64-unknown-linux-gnu", module.functions.items[0], .{ .generic_cfg_selector = true });
        defer selected.deinit(a);
        const actual = try encoding.encodeFunction(a, selected);
        defer a.free(actual);
        try std.testing.expectEqualSlices(u8, bytes, actual);
        try std.testing.expectEqual(facts, call.args.items[0].attrs);
    };
    original.args.items[0].attrs = null;
    for (0..12) |variant| {
        var call = original;
        call.args = try original.args.clone(a);
        defer call.args.deinit(a);
        switch (variant) {
            0 => call.tail_kind = "musttail",
            1 => call.inline_asm.?.template = "nop",
            2 => call.inline_asm.?.constraints = "{rdi},~{memory}",
            3 => call.ret_attrs = "noundef",
            4 => call.args.items[0].attrs = "sret(i64)",
            5 => call.args.items[0].attrs = "signext",
            6 => call.args.items[0].attrs = "inreg",
            7 => call.args.items[0].abi_x87_memory = true,
            8 => call.args.items[0].abi_split_integer = true,
            9 => call.native_query = .cpuid,
            10 => call.va_arg = true,
            11 => call.attrs = "#0 byval(i64)",
            else => unreachable,
        }
        try std.testing.expect(asm_forms.classify(call) == null);
    }
}

test "system assembly validates constraints and preserves simultaneous inputs" {
    for (0..7) |count| {
        var source: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer source.deinit();
        const w = &source.writer;
        try w.writeAll("define i64 @f(i64 %a, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f) {\nentry:\n %r = call i64 asm sideeffect \"syscall\", \"={rax}");
        for (asm_forms.syscall_inputs[0 .. count + 1]) |constraint| try w.print(",{s}", .{constraint});
        try w.print(",{s}\"(i64 39", .{asm_forms.syscall_clobbers});
        const values = [_][]const u8{ "%f", "%e", "%d", "%c", "%b", "%a" };
        for (values[0..count]) |value| try w.print(", i64 {s}", .{value});
        try w.writeAll(")\n %sum = add i64 %r, %c\n ret i64 %sum\n}\n");
        var module = try ir.Module.parse(std.testing.allocator, source.written());
        defer module.deinit();
        try module.verify();
        const call = module.functions.items[0].blocks.items[0].instructions.items[0].kind.call;
        try std.testing.expectEqual(@as(u3, @intCast(count)), asm_forms.classify(call).?.linux_syscall);
        for (0..8) |mutation| {
            var invalid = call;
            switch (mutation) {
                0 => invalid.inline_asm.?.sideeffect = false,
                1 => invalid.inline_asm.?.template = "syscall; ret",
                2 => invalid.inline_asm.?.constraints = "={rax},{rax},~{memory}",
                3 => invalid.ret_ty = .{ .int = 32 },
                4 => invalid.calling_conv = "fastcc",
                5 => invalid.operand_bundle = "[ \"deopt\"() ]",
                6 => invalid.raw_args = "i64 39",
                7 => invalid.tail_kind = "musttail",
                else => unreachable,
            }
            try std.testing.expect(asm_forms.classify(invalid) == null);
        }
        var machine = try codegen.x86_64.lowerFunctionWithOptions(std.testing.allocator, "x86_64-unknown-linux-gnu", module.functions.items[0], .{ .generic_cfg_selector = true });
        defer machine.deinit(std.testing.allocator);
        const bytes = try encoding.encodeFunction(std.testing.allocator, machine);
        defer std.testing.allocator.free(bytes);
        try std.testing.expect(std.mem.indexOf(u8, bytes, &.{ 0x0f, 0x05 }) != null);
        if (count >= 4) try std.testing.expect(std.mem.indexOf(u8, bytes, &.{ 0x49, 0x89, 0xca, 0x0f, 0x05 }) != null);
        // Hints and validated facts must preserve the exact simultaneous input
        // transfer and machine effects, across every supported syscall arity.
        for ([_]?[]const u8{ null, "tail", "notail" }) |tail| {
            for ([_]?[]const u8{ null, "noundef", "range(i64 -4096, 4096)", "noundef range(i64 32, 0)" }) |facts| {
                var decorated = call;
                decorated.tail_kind = tail;
                decorated.ret_attrs = facts;
                decorated.attrs = "#0";
                for (decorated.args.items) |*arg| arg.attrs = facts;
                try std.testing.expectEqual(@as(u3, @intCast(count)), asm_forms.classify(decorated).?.linux_syscall);
                module.functions.items[0].blocks.items[0].instructions.items[0].kind.call = decorated;
                var with_facts = try codegen.x86_64.lowerFunctionWithOptions(std.testing.allocator, "x86_64-unknown-linux-gnu", module.functions.items[0], .{ .generic_cfg_selector = true });
                defer with_facts.deinit(std.testing.allocator);
                const decorated_bytes = try encoding.encodeFunction(std.testing.allocator, with_facts);
                defer std.testing.allocator.free(decorated_bytes);
                try std.testing.expectEqualSlices(u8, bytes, decorated_bytes);
                try std.testing.expectEqual(facts, decorated.args.items[0].attrs);
            }
        }
        for (call.args.items) |*arg| arg.attrs = null;
        module.functions.items[0].blocks.items[0].instructions.items[0].kind.call = call;
        for ([_][]const u8{ "signext", "zeroext", "inreg", "noalias", "range(i32 0, 32)", "range(i64 1, 1)", "range(i64 0, 18446744073709551616)", "noundef unknown" }) |facts| {
            var invalid = call;
            invalid.ret_attrs = facts;
            try std.testing.expect(asm_forms.classify(invalid) == null);
            invalid.ret_attrs = null;
            invalid.args.items[0].attrs = facts;
            try std.testing.expect(asm_forms.classify(invalid) == null);
            invalid.args.items[0].attrs = null;
        }
        var invalid_attributes = call;
        invalid_attributes.attrs = "#0 byval(i64)";
        try std.testing.expect(asm_forms.classify(invalid_attributes) == null);
    }
}

test "system assembly snapshot validates full layout and an unused syscall result" {
    const text = try std.fmt.allocPrint(std.testing.allocator, "define void @snapshot(ptr %p) {{\nentry:\n call void asm sideeffect \"{s}\", \"{s}\"(ptr %p)\n %unused = call i64 asm sideeffect \"syscall\", \"={{rax}},{{rax}},{s}\"(i64 39)\n ret void\n}}\n", .{ asm_forms.snapshot_template, asm_forms.snapshot_constraints, asm_forms.syscall_clobbers });
    defer std.testing.allocator.free(text);
    var module = try ir.Module.parse(std.testing.allocator, text);
    defer module.deinit();
    try module.verify();
    const call = module.functions.items[0].blocks.items[0].instructions.items[0].kind.call;
    try std.testing.expect(asm_forms.classify(call).? == .register_snapshot);
    var invalid = call;
    invalid.inline_asm.?.constraints = "{rdi},~{memory}";
    try std.testing.expect(asm_forms.classify(invalid) == null);
    var machine = try codegen.x86_64.lowerFunctionWithOptions(std.testing.allocator, "x86_64-unknown-linux-gnu", module.functions.items[0], .{ .generic_cfg_selector = true });
    defer machine.deinit(std.testing.allocator);
    const bytes = try encoding.encodeFunction(std.testing.allocator, machine);
    defer std.testing.allocator.free(bytes);
    var size: usize = 0;
    for (machine.instructions.items) |inst| size += encoding.instructionSize(inst);
    try std.testing.expectEqual(size, bytes.len);
    try std.testing.expect(std.mem.indexOf(u8, bytes, &.{ 0x48, 0x89, 0x87, 0x80, 0, 0, 0 }) != null);
}

test "standalone GNU asm emits PAUSE and preserves the empty memory barrier" {
    const text =
        \\define void @wait() {
        \\entry:
        \\  call void asm sideeffect "", "~{memory},~{dirflag},~{fpsr},~{flags}"()
        \\  call void asm sideeffect "pause", "~{dirflag},~{fpsr},~{flags}"()
        \\  ret void
        \\}
    ;
    const gpa = std.testing.allocator;
    var module = try ir.Module.parse(gpa, text);
    defer module.deinit();
    try module.verify();
    const function = module.functions.items[0];
    const ops = function.blocks.items[0].instructions.items;
    try std.testing.expect(asm_forms.classify(ops[0].kind.call).? == .compiler_barrier);
    try std.testing.expect(asm_forms.classify(ops[1].kind.call).? == .spin_pause);
    var machine = try codegen.x86_64.lowerFunctionWithOptions(gpa, "x86_64-unknown-linux-gnu", function, .{ .generic_cfg_selector = true });
    defer machine.deinit(gpa);
    var pause_count: usize = 0;
    for (machine.instructions.items) |op| if (op == .pause) {
        pause_count += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), pause_count);
    const bytes = try encoding.encodeFunction(gpa, machine);
    defer gpa.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, &.{ 0xf3, 0x90 }) != null);
    try std.testing.expectEqual(@as(u32, 2), encoding.instructionSize(.pause));
    for (0..6) |i| {
        var call = ops[1].kind.call;
        switch (i) {
            0 => call.inline_asm.?.sideeffect = false,
            1 => call.inline_asm.?.constraints = "~{rax},~{dirflag},~{fpsr},~{flags}",
            2 => call.inline_asm.?.template = "pause;pause",
            3 => call.ret_ty = .{ .int = 32 },
            4 => call.tail_kind = "musttail",
            5 => call.operand_bundle = "[ \"deopt\"() ]",
            else => unreachable,
        }
        try std.testing.expect(asm_forms.classify(call) == null);
    }
}

test "locked x86 stack barrier retains its write, flags and encoded size" {
    const text =
        \\define void @barrier() {
        \\entry:
        \\  call void asm sideeffect "lock; orl $$0,(%rsp)", "~{memory},~{dirflag},~{fpsr},~{flags}"()
        \\  ret void
        \\}
    ;
    const gpa = std.testing.allocator;
    var module = try ir.Module.parse(gpa, text);
    defer module.deinit();
    try module.verify();
    const f = module.functions.items[0];
    const call = f.blocks.items[0].instructions.items[0].kind.call;
    try std.testing.expect(asm_forms.classify(call).? == .locked_stack_barrier);
    var without_memory = call;
    without_memory.inline_asm.?.constraints = "~{dirflag},~{fpsr},~{flags}";
    try std.testing.expect(asm_forms.classify(without_memory) == null);
    var without_sideeffect = call;
    without_sideeffect.inline_asm.?.sideeffect = false;
    try std.testing.expect(asm_forms.classify(without_sideeffect) == null);
    var m = try codegen.x86_64.lowerFunctionWithOptions(gpa, "x86_64-unknown-linux-musl", f, .{ .generic_cfg_selector = true });
    defer m.deinit(gpa);
    const bytes = try encoding.encodeFunction(gpa, m);
    defer gpa.free(bytes);
    try std.testing.expect(std.mem.find(u8, bytes, &.{ 0xf0, 0x83, 0x0c, 0x24, 0x00 }) != null);
    try std.testing.expectEqual(@as(u32, 5), encoding.instructionSize(.lock_or_zero_rsp));
}

test "standalone GNU HLT retains a volatile memory clobber and the following return" {
    const gpa = std.testing.allocator;
    var module = try ir.Module.parse(gpa,
        \\define void @halt() {
        \\entry:
        \\  call void asm sideeffect "hlt", "~{memory},~{dirflag},~{fpsr},~{flags}"()
        \\  ret void
        \\}
    );
    defer module.deinit();
    try module.verify();
    const function = module.functions.items[0];
    const call = function.blocks.items[0].instructions.items[0].kind.call;
    try std.testing.expect(asm_forms.classify(call).? == .halt);
    var machine = try codegen.x86_64.lowerFunctionWithOptions(gpa, "x86_64-unknown-linux-musl", function, .{ .generic_cfg_selector = true });
    defer machine.deinit(gpa);
    const bytes = try encoding.encodeFunction(gpa, machine);
    defer gpa.free(bytes);
    try std.testing.expectEqual(@as(u32, 1), encoding.instructionSize(.hlt));
    try std.testing.expect(std.mem.find(u8, bytes, &.{0xf4}) != null);
    try std.testing.expectEqual(@as(u8, 0xc3), bytes[bytes.len - 1]);
    for (0..4) |i| {
        var changed = call;
        switch (i) {
            0 => changed.inline_asm.?.sideeffect = false,
            1 => changed.inline_asm.?.constraints = "~{memory},~{rax}",
            2 => changed.inline_asm.?.template = "hlt;ret",
            3 => changed.ret_ty = .{ .int = 32 },
            else => unreachable,
        }
        try std.testing.expect(asm_forms.classify(changed) == null);
    }
}
