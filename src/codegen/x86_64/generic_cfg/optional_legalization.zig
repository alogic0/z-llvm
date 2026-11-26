//! Ordered optional rewrites. The driver owns retry policy and termination.
//! Stage order is semantic: every rewrite restarts this search.
const std = @import("std");
const ir = @import("../../../ir.zig");
const machine = @import("../machine.zig");
const profiling = @import("../../../compilation_profile.zig");

pub const Stage = enum {
    @"limb_integers.zig.legalize",
    @"client_request_literals.zig.legalize",
    @"variadic_values.zig.legalize",
    @"floating_atomics.zig.legalize",
    @"incoming_byval80.zig.legalize",
    @"aligned_stack.zig.legalize",
    @"floating_vectors.zig.legalize",
    @"binary128_arithmetic.zig.legalize",
    @"floating_payloads.zig.legalize",
    @"integer_vectors.zig.legalize",
    @"integer_memory.zig.legalize",
    @"pair_memory.zig.legalize",
    @"wide_integer_forms.zig.legalizeForPhysicalAbi",
    @"flag_pair_values.zig.legalize",
    @"overflow_values.zig.legalize",
    @"comparison_forms.zig.legalize",
    @"word_arithmetic.zig.legalize",
    @"integer_forms.zig.legalize",
    @"pair_arithmetic.zig.legalize",
    @"integer_intrinsics.zig.legalize",
    @"scalar_forms.zig.legalize",
    @"indirect_phi_slots.zig.legalize",
    @"switch_phi_edges.zig.legalize",
    @"switch_forms.zig.legalize",
    @"boolean_values.zig.legalize",
    @"narrow_abi.zig.legalize",
    @"abi_legalization.zig.integerPair",
    @"abi_legalization.zig.paddedHalf",
    @"word_pair_values.zig.legalize",
    @"word_pair_memory.zig.legalize",
    @"floating_pair_loads.zig.legalize",
    @"floating_vector_views.zig.legalize",
    @"readonly_table_offsets.zig.legalize",
    @"padded_frame.zig.legalize",
    @"padded_frame.zig.legalizeStorage",
    @"address_forms.zig.legalize",
    @"stack_addresses.zig.legalize",
    @"pointer_values.zig.legalize",
    @"global_memory.zig.legalize",
    @"block_order.zig.legalize",
    @"half_memory.zig.legalizeOrdinaryStores",
    @"scalar_vector_select.zig.legalize",
    @"scalar_integer_conversions.zig.legalize",
    @"extended_math_intrinsics.zig.legalize",
    @"half_math_intrinsics.zig.legalize",
    @"floating_remainders.zig.legalize",
    @"half_classification.zig.legalize",
    @"integer_call_literals.zig.legalize",
    @"pair_memory.zig.legalizeScalarPointers",
    @"indirect_phi_slots.zig.legalizeAll",
    @"stack_addresses.zig.legalizeEscapingOffsets",
    @"hardware_queries.zig.legalize",
    @"floating_payload_intrinsics.zig.legalize",
    @"extended_sret_payloads.zig.legalize",
    @"prefetch_hints.zig.legalize",
    @"narrow_abi.zig.legalizeSelfTail",
    @"narrow_abi.zig.legalizeSigned",
    @"narrow_abi.zig.legalizeTail",
    @"memory_bitcasts.zig.legalize",
    @"memory_bytes.zig.legalize",
};

pub const Rewrite = struct {
    function: ir.Function,
    retry_original: bool,
    retain_labels: bool = false,
    retain_all_labels: bool = false,
    profile_stage: usize,
    profile_allocation_bytes: u64,
};

pub const Budget = struct {
    remaining: usize = 1024,
    pub fn consume(budget: *Budget) !void {
        if (budget.remaining == 0) return error.OptionalLegalizationLimitExceeded;
        budget.remaining -= 1;
    }
};

pub fn next(allocator: std.mem.Allocator, function: ir.Function, context: ?*const machine.ReadOnlyModuleContext, profile: ?*profiling.Profile) !?Rewrite {
    const scope = profiling.enter(profile, .legalize);
    defer scope.end();
    var no_vector_or_float = false;
    if (try apply(.@"narrow_abi.zig.legalizeSelfTail", allocator, function, context, profile, &no_vector_or_float)) |rewrite| return rewrite;
    if (try apply(.@"narrow_abi.zig.legalizeTail", allocator, function, context, profile, &no_vector_or_float)) |rewrite| return rewrite;
    if (try apply(.@"narrow_abi.zig.legalizeSigned", allocator, function, context, profile, &no_vector_or_float)) |rewrite| return rewrite;
    if (try apply(.@"memory_bytes.zig.legalize", allocator, function, context, profile, &no_vector_or_float)) |rewrite| return rewrite;
    if (try apply(.@"memory_bitcasts.zig.legalize", allocator, function, context, profile, &no_vector_or_float)) |rewrite| return rewrite;
    inline for (std.enums.values(Stage)) |stage| {
        if (stage == .@"narrow_abi.zig.legalizeSelfTail" or stage == .@"narrow_abi.zig.legalizeSigned" or stage == .@"narrow_abi.zig.legalizeTail" or stage == .@"memory_bitcasts.zig.legalize" or stage == .@"memory_bytes.zig.legalize") continue;
        if (try apply(stage, allocator, function, context, profile, &no_vector_or_float)) |rewrite| return rewrite;
    }
    return null;
}

fn apply(comptime stage: Stage, allocator: std.mem.Allocator, function: ir.Function, context: ?*const machine.ReadOnlyModuleContext, profile: ?*profiling.Profile, no_vector_or_float: *bool) !?Rewrite {
    var attempt = profiling.Attempt.init(profile, @backingInt(stage), @tagName(stage), allocator);
    defer attempt.end();
    const measured = attempt.allocator();
    const candidate = try switch (stage) {
        .@"limb_integers.zig.legalize" => @import("limb_integers.zig").legalizeWithTypeCheck(measured, function, context, no_vector_or_float),
        .@"client_request_literals.zig.legalize" => @import("client_request_literals.zig").legalize(measured, function),
        .@"variadic_values.zig.legalize" => @import("variadic_values.zig").legalize(measured, function),
        .@"floating_atomics.zig.legalize" => @import("floating_atomics.zig").legalize(measured, function),
        .@"incoming_byval80.zig.legalize" => @import("incoming_byval80.zig").legalize(measured, function, context),
        .@"aligned_stack.zig.legalize" => @import("aligned_stack.zig").legalize(measured, function, context),
        .@"floating_vectors.zig.legalize" => @import("floating_vectors.zig").legalize(measured, function, context),
        .@"binary128_arithmetic.zig.legalize" => if (no_vector_or_float.*) null else @import("binary128_arithmetic.zig").legalize(measured, function),
        .@"floating_payloads.zig.legalize" => if (no_vector_or_float.*) null else @import("floating_payloads.zig").legalize(measured, function, context),
        .@"integer_vectors.zig.legalize" => if (no_vector_or_float.*) null else @import("integer_vectors.zig").legalize(measured, function, context),
        .@"integer_memory.zig.legalize" => @import("integer_memory.zig").legalize(measured, function, context),
        .@"pair_memory.zig.legalize" => @import("pair_memory.zig").legalize(measured, function, context),
        .@"wide_integer_forms.zig.legalizeForPhysicalAbi" => @import("wide_integer_forms.zig").legalizeForPhysicalAbi(measured, function),
        .@"flag_pair_values.zig.legalize" => @import("flag_pair_values.zig").legalize(measured, function),
        .@"overflow_values.zig.legalize" => @import("overflow_values.zig").legalizeWithContext(measured, function, context),
        .@"comparison_forms.zig.legalize" => @import("comparison_forms.zig").legalize(measured, function, context),
        .@"word_arithmetic.zig.legalize" => @import("word_arithmetic.zig").legalize(measured, function),
        .@"integer_forms.zig.legalize" => @import("integer_forms.zig").legalize(measured, function),
        .@"pair_arithmetic.zig.legalize" => @import("pair_arithmetic.zig").legalize(measured, function),
        .@"integer_intrinsics.zig.legalize" => @import("integer_intrinsics.zig").legalize(measured, function),
        .@"scalar_forms.zig.legalize" => @import("scalar_forms.zig").legalize(measured, function),
        .@"indirect_phi_slots.zig.legalize" => @import("indirect_phi_slots.zig").legalize(measured, function),
        .@"switch_phi_edges.zig.legalize" => @import("switch_phi_edges.zig").legalize(measured, function),
        .@"switch_forms.zig.legalize" => @import("switch_forms.zig").legalize(measured, function),
        .@"boolean_values.zig.legalize" => @import("boolean_values.zig").legalize(measured, function),
        .@"narrow_abi.zig.legalize" => @import("narrow_abi.zig").legalize(measured, function),
        .@"abi_legalization.zig.integerPair" => @import("abi_legalization.zig").integerPair(measured, function),
        .@"abi_legalization.zig.paddedHalf" => @import("abi_legalization.zig").paddedHalf(measured, function),
        .@"word_pair_values.zig.legalize" => @import("word_pair_values.zig").legalize(measured, function, context),
        .@"word_pair_memory.zig.legalize" => @import("word_pair_memory.zig").legalize(measured, function, context),
        .@"floating_pair_loads.zig.legalize" => @import("floating_pair_loads.zig").legalize(measured, function, context),
        .@"floating_vector_views.zig.legalize" => @import("floating_vector_views.zig").legalize(measured, function, context),
        .@"readonly_table_offsets.zig.legalize" => @import("readonly_table_offsets.zig").legalize(measured, function, context),
        .@"padded_frame.zig.legalize" => @import("padded_frame.zig").legalize(measured, function, context),
        .@"padded_frame.zig.legalizeStorage" => @import("padded_frame.zig").legalizeStorage(measured, function, context),
        .@"address_forms.zig.legalize" => @import("address_forms.zig").legalize(measured, function, context),
        .@"stack_addresses.zig.legalize" => @import("stack_addresses.zig").legalize(measured, function, context),
        .@"pointer_values.zig.legalize" => @import("pointer_values.zig").legalize(measured, function, context),
        .@"global_memory.zig.legalize" => @import("global_memory.zig").legalize(measured, function, context),
        .@"block_order.zig.legalize" => @import("block_order.zig").legalize(measured, function),
        .@"half_memory.zig.legalizeOrdinaryStores" => @import("half_memory.zig").legalizeOrdinaryStores(measured, function, context),
        .@"scalar_vector_select.zig.legalize" => @import("scalar_vector_select.zig").legalize(measured, function),
        .@"scalar_integer_conversions.zig.legalize" => @import("scalar_integer_conversions.zig").legalize(measured, function),
        .@"extended_math_intrinsics.zig.legalize" => @import("extended_math_intrinsics.zig").legalize(measured, function, context),
        .@"half_math_intrinsics.zig.legalize" => @import("half_math_intrinsics.zig").legalize(measured, function),
        .@"floating_remainders.zig.legalize" => @import("floating_remainders.zig").legalize(measured, function, context),
        .@"half_classification.zig.legalize" => @import("half_classification.zig").legalize(measured, function),
        .@"integer_call_literals.zig.legalize" => @import("integer_call_literals.zig").legalize(measured, function),
        .@"pair_memory.zig.legalizeScalarPointers" => @import("pair_memory.zig").legalizeScalarPointers(measured, function, context),
        .@"indirect_phi_slots.zig.legalizeAll" => @import("indirect_phi_slots.zig").legalizeAll(measured, function),
        .@"stack_addresses.zig.legalizeEscapingOffsets" => @import("stack_addresses.zig").legalizeEscapingOffsets(measured, function, context),
        .@"hardware_queries.zig.legalize" => @import("hardware_queries.zig").legalize(measured, function, context),
        .@"floating_payload_intrinsics.zig.legalize" => @import("floating_payload_intrinsics.zig").legalize(measured, function),
        .@"extended_sret_payloads.zig.legalize" => @import("extended_sret_payloads.zig").legalize(measured, function, context),
        .@"prefetch_hints.zig.legalize" => @import("prefetch_hints.zig").legalize(measured, function),
        .@"narrow_abi.zig.legalizeSelfTail" => @import("narrow_abi.zig").legalizeSelfTail(measured, function),
        .@"narrow_abi.zig.legalizeSigned" => @import("narrow_abi.zig").legalizeSigned(measured, function),
        .@"narrow_abi.zig.legalizeTail" => @import("narrow_abi.zig").legalizeTail(measured, function),
        .@"memory_bitcasts.zig.legalize" => @import("memory_bitcasts.zig").legalize(measured, function, context),
        .@"memory_bytes.zig.legalize" => @import("memory_bytes.zig").legalize(measured, function, context),
    };
    attempt.outcome = if (candidate != null) .rewritten else .unchanged;
    return if (candidate) |rewritten| .{
        .function = rewritten,
        .retry_original = switch (stage) {
            .@"floating_vectors.zig.legalize" => true,
            .@"comparison_forms.zig.legalize" => !@import("comparison_forms.zig").requiresLiteralOperands(function),
            .@"word_arithmetic.zig.legalize",
            .@"integer_forms.zig.legalize",
            .@"pair_arithmetic.zig.legalize",
            .@"switch_phi_edges.zig.legalize",
            .@"address_forms.zig.legalize",
            .@"stack_addresses.zig.legalize",
            .@"pointer_values.zig.legalize",
            .@"block_order.zig.legalize",
            .@"half_memory.zig.legalizeOrdinaryStores",
            .@"scalar_vector_select.zig.legalize",
            .@"scalar_integer_conversions.zig.legalize",
            .@"extended_math_intrinsics.zig.legalize",
            .@"half_math_intrinsics.zig.legalize",
            .@"floating_remainders.zig.legalize",
            .@"half_classification.zig.legalize",
            .@"integer_call_literals.zig.legalize",
            .@"pair_memory.zig.legalizeScalarPointers",
            .@"indirect_phi_slots.zig.legalizeAll",
            .@"stack_addresses.zig.legalizeEscapingOffsets",
            .@"hardware_queries.zig.legalize",
            => true,
            else => false,
        },
        .retain_all_labels = stage == .@"narrow_abi.zig.legalizeSelfTail" or stage == .@"memory_bytes.zig.legalize",
        .retain_labels = switch (stage) {
            .@"variadic_values.zig.legalize" => true,
            .@"floating_atomics.zig.legalize" => true,
            .@"switch_phi_edges.zig.legalize", .@"switch_forms.zig.legalize" => true,
            else => false,
        },
        .profile_stage = @backingInt(stage),
        .profile_allocation_bytes = attempt.allocations.bytes(),
    } else null;
}

test "optional legalization budget fails closed instead of recursing indefinitely" {
    var budget: Budget = .{ .remaining = 2 };
    try budget.consume();
    try budget.consume();
    try std.testing.expectError(error.OptionalLegalizationLimitExceeded, budget.consume());
    try std.testing.expectEqual(0, budget.remaining);
}

test "optional legalization profiling records every registered stage" {
    var module = try ir.Module.parse(std.testing.allocator, "define void @observe() {\nentry:\n ret void\n}\n");
    defer module.deinit();
    var profile = profiling.Profile.init(std.testing.allocator, std.testing.io);
    defer profile.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expect((try next(arena.allocator(), module.functions.items[0], null, &profile)) == null);
    try std.testing.expectEqual(std.enums.values(Stage).len, profile.legalizer_count);
    for (std.enums.values(Stage), 0..) |stage, index| {
        try std.testing.expectEqualStrings(@tagName(stage), profile.legalizers[index].stage);
        try std.testing.expectEqual(@as(u64, 1), profile.legalizers[index].attempts);
        try std.testing.expectEqual(@as(u64, 0), profile.legalizers[index].errors);
    }
}

test "optional type scan publishes absence only after a complete limb walk" {
    const limb = @import("limb_integers.zig");
    const Case = struct { text: []const u8, absent: bool };
    const cases = [_]Case{
        .{ .text = "define i32 @f(i32 %x) {\nentry:\n %r = add i32 %x, 1\n ret i32 %r\n}\n", .absent = true },
        .{ .text = "define float @f() {\nentry:\n ret float 1.0\n}\n", .absent = false },
        .{ .text = "define void @f() {\nentry:\n %slot = alloca x86_fp80\n ret void\n}\n", .absent = false },
        .{ .text = "define void @f(ptr %p) {\nentry:\n store half undef, ptr %p\n ret void\n}\n", .absent = false },
        .{ .text = "define void @f(ptr %p) {\nentry:\n %v = getelementptr fp128, ptr %p, i32 1\n ret void\n}\n", .absent = false },
        .{ .text = "define i32 @f(<4 x i32> %v) {\nentry:\n %x = extractelement <4 x i32> %v, i32 0\n ret i32 %x\n}\n", .absent = false },
        .{ .text = "define void @f(<4 x i140> %v) {\nentry:\n ret void\n}\n", .absent = false },
        .{ .text = "define void @f() {\nentry:\n %x = add i256 1, 2\n %y = alloca i32\n ret void\n}\n", .absent = false },
    };
    for (cases) |case| {
        var module = try ir.Module.parse(std.testing.allocator, case.text);
        defer module.deinit();
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var absent = !case.absent;
        _ = try limb.legalizeWithTypeCheck(arena.allocator(), module.functions.items[0], null, &absent);
        try std.testing.expectEqual(case.absent, absent);
    }
}

test "optional type scan keeps opaque calls and discards previous function facts" {
    var module = try ir.Module.parse(std.testing.allocator, "define void @f() {\nentry:\n call void @g()\n ret void\n}\n");
    defer module.deinit();
    const function = module.functions.items[0];
    const inst = &function.blocks.items[0].instructions.items[0];
    const limb = @import("limb_integers.zig");
    var absent = false;
    try std.testing.expect((try limb.legalizeWithTypeCheck(std.testing.allocator, function, null, &absent)) == null);
    try std.testing.expect(absent);
    inst.kind.call.callee_function_ty = "void ()";
    try std.testing.expect((try limb.legalizeWithTypeCheck(std.testing.allocator, function, null, &absent)) == null);
    try std.testing.expect(!absent);
    inst.removed = true;
    try std.testing.expect((try limb.legalizeWithTypeCheck(std.testing.allocator, function, null, &absent)) == null);
    try std.testing.expect(absent);
}

test "optional type scan retains positive rewrites and the original allocation error" {
    inline for (.{
        .{ Stage.@"binary128_arithmetic.zig.legalize", "define i1 @h(half %a, half %b) {\nentry:\n %r = fcmp oeq half %a, %b\n ret i1 %r\n}\n" },
        .{ Stage.@"floating_payloads.zig.legalize", "define float @constant() {\nentry:\n ret float 1.0\n}\n" },
        .{ Stage.@"integer_vectors.zig.legalize", "define void @v(ptr %p) {\nentry:\n %x = load <2 x i32>, ptr %p, align 1\n ret void\n}\n" },
    }) |case| {
        var module = try ir.Module.parse(std.testing.allocator, case[1]);
        defer module.deinit();
        const function = module.functions.items[0];
        var absent = true;
        const donor = try apply(.@"limb_integers.zig.legalize", std.testing.allocator, function, null, null, &absent);
        try std.testing.expect(donor == null and !absent);
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
        try std.testing.expectError(error.OutOfMemory, apply(case[0], failing.allocator(), function, null, null, &absent));
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        try std.testing.expect((try apply(case[0], arena.allocator(), function, null, null, &absent)) != null);
    }
}
