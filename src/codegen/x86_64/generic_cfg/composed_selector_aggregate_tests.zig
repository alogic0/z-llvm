const std = @import("std");
const ir = @import("../../../ir.zig");
const encoding = @import("../../../mc/encoding.zig");
const machine = @import("../machine.zig");
const verify = @import("../verify.zig");
const selector_aggregate = @import("composed_selector_aggregate.zig");
const selector = @import("composed_selector_impl.zig");
const selector_state = @import("composed_selector_state.zig");
const state_data = @import("composed_selector_state_data.zig");

const DoublePair = extern struct {
    first: f64,
    second: f64,
};

const FloatVectorPair = extern struct {
    value: [2]f32,
};

test "generic cfg selector returns exact SSE aggregate leaves" {
    const input =
        \\define { double, double } @double_pair(double %a, double %b) {
        \\entry:
        \\  %first = insertvalue { double, double } poison, double %a, 0
        \\  %pair = insertvalue { double, double } %first, double %b, 1
        \\  ret { double, double } %pair
        \\}
        \\
        \\define { <2 x float> } @float_pair(float %a, float %b) {
        \\entry:
        \\  %lane0 = insertelement <2 x float> poison, float %a, i64 0
        \\  %lanes = insertelement <2 x float> %lane0, float %b, i64 1
        \\  %pair = insertvalue { <2 x float> } poison, <2 x float> %lanes, 0
        \\  ret { <2 x float> } %pair
        \\}
        \\
    ;
    var module = try ir.Module.parse(std.testing.allocator, input);
    defer module.deinit();
    try module.verify();

    var double_machine = machine.MachineFunction.init("double_pair", module.functions.items[0].ret_ty);
    defer double_machine.deinit(std.testing.allocator);
    try std.testing.expectEqual(selector.SelectionResult.selected, try selector.tryLowerComposedCfg(
        std.testing.allocator,
        &double_machine,
        module.functions.items[0],
    ));
    try verify.verifyFunction(double_machine);
    const double_bytes = try encoding.encodeFunction(std.testing.allocator, double_machine);
    defer std.testing.allocator.free(double_bytes);
    const double_mapping = try executableMapping(double_bytes);
    defer std.posix.munmap(double_mapping);
    const double_pair: *const fn (f64, f64) callconv(.c) DoublePair = @ptrCast(double_mapping.ptr);
    const doubles = double_pair(@as(f64, @bitCast(@as(u64, 0x7ff8000000001234))), -0.0);
    try std.testing.expectEqual(@as(u64, 0x7ff8000000001234), @as(u64, @bitCast(doubles.first)));
    try std.testing.expectEqual(@as(u64, 0x8000000000000000), @as(u64, @bitCast(doubles.second)));

    var float_machine = machine.MachineFunction.init("float_pair", module.functions.items[1].ret_ty);
    defer float_machine.deinit(std.testing.allocator);
    const float_selection = try selector.tryLowerComposedCfg(
        std.testing.allocator,
        &float_machine,
        module.functions.items[1],
    );
    try std.testing.expectEqual(selector.SelectionResult.selected, float_selection);
    try verify.verifyFunction(float_machine);
    const float_bytes = try encoding.encodeFunction(std.testing.allocator, float_machine);
    defer std.testing.allocator.free(float_bytes);
    const float_mapping = try executableMapping(float_bytes);
    defer std.posix.munmap(float_mapping);
    const float_pair: *const fn (f32, f32) callconv(.c) FloatVectorPair = @ptrCast(float_mapping.ptr);
    const floats = float_pair(@as(f32, @bitCast(@as(u32, 0x7fa01234))), -0.0).value;
    try std.testing.expectEqual(@as(u32, 0x7fa01234), @as(u32, @bitCast(floats[0])));
    try std.testing.expectEqual(@as(u32, 0x80000000), @as(u32, @bitCast(floats[1])));
}

test "mixed SysV return preserves GP and SSE bits in either field order" {
    const source =
        \\define { i64, double } @word_first(i64 %a, double %b) {
        \\entry:
        \\  %p = insertvalue { i64, double } poison, i64 %a, 0
        \\  %q = insertvalue { i64, double } %p, double %b, 1
        \\  ret { i64, double } %q
        \\}
        \\define { double, i64 } @float_first(i64 %a, double %b) {
        \\entry:
        \\  %p = insertvalue { double, i64 } poison, double %b, 0
        \\  %q = insertvalue { double, i64 } %p, i64 %a, 1
        \\  ret { double, i64 } %q
        \\}
    ;
    const WordFirst = extern struct { value: i64, fp: f64 };
    const FloatFirst = extern struct { fp: f64, value: i64 };
    var module = try ir.Module.parse(std.testing.allocator, source);
    defer module.deinit();
    try module.verify();
    inline for (.{ WordFirst, FloatFirst }, 0..) |Pair, i| {
        const function = module.functions.items[i];
        var m = machine.MachineFunction.init(function.name, function.ret_ty);
        defer m.deinit(std.testing.allocator);
        try std.testing.expectEqual(selector.SelectionResult.selected, try selector.tryLowerComposedCfg(std.testing.allocator, &m, function));
        try verify.verifyFunction(m);
        const bytes = try encoding.encodeFunction(std.testing.allocator, m);
        defer std.testing.allocator.free(bytes);
        const mapping = try executableMapping(bytes);
        defer std.posix.munmap(mapping);
        const invoke: *const fn (i64, f64) callconv(.c) Pair = @ptrCast(mapping.ptr);
        const payload: u64 = 0x7ff8_4321_1234_5678;
        const result = invoke(-0x1_1234_5678, @bitCast(payload));
        try std.testing.expectEqual(@as(i64, -0x1_1234_5678), result.value);
        try std.testing.expectEqual(payload, @as(u64, @bitCast(result.fp)));
    }
}

test "x86_64 verifier rejects incomplete SSE aggregate return registers" {
    var missing_second = machine.MachineFunction.init("missing_second", .{ .aggregate = "{ double, double }" });
    defer missing_second.deinit(std.testing.allocator);
    try missing_second.instructions.appendSlice(std.testing.allocator, &.{
        .{ .mov_imm64_xmm0 = 0 },
        .ret,
    });
    try std.testing.expectError(error.ReturnRegisterUndefined, verify.verifyFunction(missing_second));

    var incomplete_packed = machine.MachineFunction.init("incomplete_packed", .{ .aggregate = "{ <2 x float> }" });
    defer incomplete_packed.deinit(std.testing.allocator);
    try incomplete_packed.instructions.appendSlice(std.testing.allocator, &.{
        .{ .mov_imm32_xmm0 = 0 },
        .ret,
    });
    try std.testing.expectError(error.ReturnRegisterUndefined, verify.verifyFunction(incomplete_packed));

    var missing_word = machine.MachineFunction.init("missing_word", .{ .aggregate = "{ i64, double }" });
    defer missing_word.deinit(std.testing.allocator);
    missing_word.entry_xmm_defined_bits[1] = 64;
    try missing_word.instructions.appendSlice(std.testing.allocator, &.{ .movapd_xmm1_xmm0, .ret });
    try std.testing.expectError(error.ReturnRegisterUndefined, verify.verifyFunction(missing_word));
}

test "split SSE aggregate return materialization is alias safe" {
    var function = machine.MachineFunction.init("swapped_pair", .{ .aggregate = "{ double, double }" });
    defer function.deinit(std.testing.allocator);
    var block_selector = state_data.ComposedBlockSelector.init(std.testing.allocator, &function);
    defer block_selector.deinit();

    try selector_state.bindValueLoc(&block_selector, "first", .{ .xmm = .{ .reg = .xmm1, .bits = 64 } });
    try selector_state.bindValueLoc(&block_selector, "second", .{ .xmm = .{ .reg = .xmm0, .bits = 64 } });
    try selector_state.bindValueLoc(&block_selector, "pair", .{ .aggregate_sse = .{
        .lanes = .{
            .{ .name = "first", .kind = .f64 },
            .{ .name = "second", .kind = .f64 },
        },
    } });

    try std.testing.expectEqual(@as(?ir.Value, null), try selector_aggregate.emitReturn(&block_selector, .{ .named = "pair" }, .split_f64x2));
    try std.testing.expectEqualSlices(machine.Instruction, &.{
        .{ .movapd_xmm = .{ .dst = .xmm2, .src = .xmm1 } },
        .{ .movapd_xmm = .{ .dst = .xmm1, .src = .xmm0 } },
        .{ .movapd_xmm = .{ .dst = .xmm0, .src = .xmm2 } },
    }, function.instructions.items);
}

test "generic cfg selector rejects incomplete and non-whitelisted SSE aggregates" {
    const input =
        \\define { double, double } @incomplete(double %a) {
        \\entry:
        \\  %first = insertvalue { double, double } poison, double %a, 0
        \\  ret { double, double } %first
        \\}
        \\
        \\define { float, float } @not_whitelisted(float %a, float %b) {
        \\entry:
        \\  %first = insertvalue { float, float } poison, float %a, 0
        \\  %pair = insertvalue { float, float } %first, float %b, 1
        \\  ret { float, float } %pair
        \\}
        \\
    ;
    var module = try ir.Module.parse(std.testing.allocator, input);
    defer module.deinit();
    try module.verify();

    for (module.functions.items) |function| {
        var rejected = machine.MachineFunction.init(function.name, function.ret_ty);
        defer rejected.deinit(std.testing.allocator);
        try std.testing.expect(try selector.tryLowerComposedCfg(std.testing.allocator, &rejected, function) != .selected);
    }
}

fn executableMapping(bytes: []const u8) ![]align(std.heap.page_size_min) u8 {
    const mapping = try std.posix.mmap(null, bytes.len, .{ .READ = true, .WRITE = true, .EXEC = true }, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    @memcpy(mapping, bytes);
    return mapping;
}

test "split SSE call return saves both physical lanes before an intervening call" {
    const input =
        \\declare { double, double } @make_pair()
        \\declare void @clobber()
        \\define double @imaginary() {
        \\entry:
        \\  %z = call { double, double } @make_pair()
        \\  call void @clobber()
        \\  %imag = extractvalue { double, double } %z, 1
        \\  ret double %imag
        \\}
    ;
    var module = try ir.Module.parse(std.testing.allocator, input);
    defer module.deinit();
    try module.verify();
    var function = machine.MachineFunction.init("imaginary", .double);
    defer function.deinit(std.testing.allocator);
    try std.testing.expectEqual(selector.SelectionResult.selected, try selector.tryLowerComposedCfg(std.testing.allocator, &function, module.functions.items[0]));
    try verify.verifyFunction(function);
    var seen: [2]bool = .{ false, false };
    for (function.instructions.items) |instruction| switch (instruction) {
        .spill_xmm64_rsp => |spill| switch (spill.reg) {
            .xmm0 => seen[0] = true,
            .xmm1 => seen[1] = true,
            else => {},
        },
        .direct_call => |call| if (std.mem.eql(u8, call.symbol, "clobber")) {
            try std.testing.expect(seen[0] and seen[1]);
            return;
        },
        else => {},
    };
    return error.TestExpectedClobberCall;
}
