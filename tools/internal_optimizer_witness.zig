//! Call the complete native fixture. The parent process computes the answers.
const std = @import("std");
const cases = @import("internal_optimizer/cases.zig");
const Value = @import("internal_ir.zig").Value;

extern fn signed_div() i8;
extern fn signed_rem() i8;
extern fn signed_compare_bitpattern() i32;
extern fn equal_compare_bitpattern() i32;
extern fn unsigned_spelling_mul() u64;
extern fn wide_mul() u128;
extern fn wide_add() u128;
extern fn wide_sub() u128;
extern fn unsigned_compare_wide() i32;
extern fn global_local_name_collision(*i32) i32;
extern fn cse_sibling(*i32, bool) i32;
extern fn cse_join(*i32, bool) i32;
extern fn cse_loop(*i32, i32) i32;
extern fn licm_counter(i32) i32;
extern fn licm_load(*i32, i32) i32;
extern fn sccp_loop_argument(i32) i32;
extern fn global_indirect_write(i32) i32;
extern var escaped_pointer: *i32;
var calls: [16][2]i32 = undefined;
var count: usize = 0;

export fn optimizer_observe(value: i32, bias: i32) callconv(.c) i32 {
    if (count < calls.len) calls[count] = .{ value, bias };
    count += 1;
    return value +% bias;
}

fn bits(n: anytype) Value {
    const width = @bitSizeOf(@TypeOf(n));
    return .{ .width = width, .bits = @as(@Int(.unsigned, width), @bitCast(n)) };
}

fn invoke(key: cases.Key) !cases.Observation {
    const n = key.input;
    var result = cases.Observation{ .result = undefined };
    const original = escaped_pointer;
    original.* = 1;
    var other: i32 = 42;
    if (key.rebound) escaped_pointer = &other;
    defer escaped_pointer = original;
    const target = escaped_pointer;
    count = 0;
    var p: i32 = if (key.function == .global_local_name_collision) 9 else -1;
    result.result = switch (key.function) {
        .signed_div => bits(signed_div()),
        .signed_rem => bits(signed_rem()),
        .signed_compare_bitpattern => bits(signed_compare_bitpattern()),
        .equal_compare_bitpattern => bits(equal_compare_bitpattern()),
        .unsigned_spelling_mul => bits(unsigned_spelling_mul()),
        .wide_mul => bits(wide_mul()),
        .wide_add => bits(wide_add()),
        .wide_sub => bits(wide_sub()),
        .unsigned_compare_wide => bits(unsigned_compare_wide()),
        .global_local_name_collision => bits(global_local_name_collision(&p)),
        .cse_sibling => bits(cse_sibling(&p, n != 0)),
        .cse_join => bits(cse_join(&p, n != 0)),
        .cse_loop => bits(cse_loop(&p, n)),
        .licm_counter => bits(licm_counter(n)),
        .licm_load => blk: {
            result.memory = .{ 7, -8, 123, -456 };
            break :blk bits(licm_load(&result.memory[0], n));
        },
        .sccp_loop_argument => bits(sccp_loop_argument(n)),
        .global_indirect_write => bits(global_indirect_write(n)),
    };
    if (key.function != .licm_load) result.memory[0] = if (key.rebound) other else p;
    result.escaped_cell = original.*;
    result.pointer_intact = escaped_pointer == target;
    if (count > calls.len) return error.ExcessObserverCalls;
    result.count = count;
    @memcpy(result.calls[0..count], calls[0..count]);
    return result;
}

pub fn main(init: std.process.Init) !void {
    // Each invocation resets its private input. Check the linked data first.
    if (escaped_pointer.* != 1) return error.WrongEscapedCellInitializer;
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    for (cases.keys) |key| {
        const observed = try invoke(key);
        try observed.write(&stdout.interface, key);
        try stdout.interface.writeByte('\n');
    }
    try stdout.interface.flush();
}
