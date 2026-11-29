const std = @import("std");
const machine = @import("machine.zig");

fn released(inst: machine.Instruction) ?u32 {
    return switch (inst) {
        .add_rsp_8 => 8,
        .add_rsp_24 => 24,
        .add_rsp_40 => 40,
        .add_rsp_56 => 56,
        .add_rsp_imm8 => |n| n,
        .add_rsp_imm32 => |n| n,
        else => null,
    };
}

/// The frame base is owned from entry until the shared or local epilogue.
/// The ordinary verifier independently checks stack alignment and control flow.
pub fn verify(f: machine.MachineFunction) !void {
    const insts = f.instructions.items;
    var frame: ?u32 = null;
    for (insts, 0..) |inst, i| switch (inst) {
        .vla_frame_enter => |n| {
            if (frame != null or n < 24 or n % 16 != 8 or n > std.math.maxInt(i32)) return error.InvalidDynamicFrame;
            var size: u32 = 0;
            for (insts[0..i]) |prefix| {
                const part: u32 = switch (prefix) {
                    .sub_rsp_8 => 8,
                    .sub_rsp_24 => 24,
                    .sub_rsp_40 => 40,
                    .sub_rsp_56 => 56,
                    .sub_rsp_imm8 => |b| b,
                    .sub_rsp_imm32 => |b| b,
                    .stack_guard_save => continue,
                    .push_imm32 => |v| if (v == 0) 8 else return error.InvalidDynamicFrame,
                    else => return error.InvalidDynamicFrame,
                };
                size = try std.math.add(u32, size, part);
            }
            if (n != size) return error.InvalidDynamicFrame;
            frame = n;
        },
        .vla_allocate_rax => |v| if (frame == null or v.element_size == 0 or v.element_size > std.math.maxInt(i32) or
            v.alignment < 16 or v.alignment > 1 << 30 or !std.math.isPowerOfTwo(v.alignment)) return error.InvalidDynamicAllocation,
        .vla_restore_rax, .vla_save_rax => if (frame == null) return error.MissingDynamicFrame,
        .vla_frame_leave => |n| if (frame == null or frame.? != n) return error.InvalidDynamicFrame,
        .ret, .tail_jump_rax, .direct_jump => {
            const n = frame orelse return error.MissingDynamicFrame;
            const before: usize = if (f.requires_stack_guard) 3 else 2;
            if (i < before or insts[i - before] != .vla_frame_leave or insts[i - before].vla_frame_leave != n or
                released(insts[i - 1]) != n) return error.InvalidDynamicReturn;
        },
        .xor_ebp_ebp, .and_rsp_neg16, .push_byval_tail_stack_ptr, .spill_rdi_rsi_rsp24, .reload_rdi_rsp24, .reload_rsi_rsp24, .fneg_x86_fp80_stack8_st0, .linux_clone_trampoline => return error.UnsupportedDynamicFrameInstruction,
        else => {},
    };
    if (frame == null) return error.MissingDynamicFrame;
}

test "dynamic frame rejects missing restore, wrong frame size and unmarked stack manipulation" {
    const verifyMachine = @import("verify.zig").verifyFunction;
    const a = std.testing.allocator;
    var body = machine.MachineFunction.init("runtime_frame", .void);
    defer body.deinit(a);
    body.has_dynamic_stack = true;
    try body.instructions.appendSlice(a, &.{
        .sub_rsp_40,                                                                        .{ .vla_frame_enter = 40 }, .vla_save_rax,
        .{ .vla_allocate_rax = .{ .element_size = 4, .alignment = 64, .count32 = false } }, .{ .vla_frame_leave = 40 }, .add_rsp_40,
        .ret,
    });
    try verifyMachine(body);
    body.instructions.items[1] = .{ .vla_frame_enter = 56 };
    try std.testing.expectError(error.InvalidDynamicFrame, verifyMachine(body));
    body.instructions.items[1] = .{ .vla_frame_enter = 40 };
    body.instructions.items[4] = .pause;
    try std.testing.expectError(error.InvalidDynamicReturn, verifyMachine(body));
    body.instructions.items[4] = .{ .vla_frame_leave = 40 };
    body.instructions.items[3].vla_allocate_rax.alignment = 24;
    try std.testing.expectError(error.InvalidDynamicAllocation, verifyMachine(body));
    body.instructions.items[3].vla_allocate_rax.alignment = 64;
    body.has_dynamic_stack = false;
    try std.testing.expectError(error.MissingDynamicFrame, verifyMachine(body));
}

test "dynamic frame return joins require a value on every incoming edge" {
    const verifyMachine = @import("verify.zig").verifyFunction;
    const a = std.testing.allocator;
    var body = machine.MachineFunction.init("shared_return", .{ .int = 32 });
    defer body.deinit(a);
    body.has_dynamic_stack = true;
    try body.instructions.appendSlice(a, &.{
        .sub_rsp_40,           .{ .vla_frame_enter = 40 }, .{ .test_arg32 = .rdi },
        .{ .je = "other" },    .{ .mov_imm_eax = 1 },      .{ .jmp = "exit" },
        .{ .label = "other" }, .{ .mov_imm_eax = 2 },      .{ .jmp = "exit" },
        .{ .label = "exit" },  .{ .vla_frame_leave = 40 }, .add_rsp_40,
        .ret,
    });
    try verifyMachine(body);
    body.instructions.items[4] = .pause;
    try std.testing.expectError(error.ReturnRegisterUndefined, verifyMachine(body));
}
