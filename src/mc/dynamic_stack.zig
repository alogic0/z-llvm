//! The low end of a variable-sized frame moves with RSP. RBP continues
//! to address the fixed frame, including spill slots and incoming arguments.
const std = @import("std");
const machine = @import("../codegen/x86_64/machine.zig");
const Inst = machine.Instruction;

pub fn fixedOperand(inst: Inst) bool {
    return switch (inst) {
        .mov_rsp_arg64,
        .mov_rsp_rdi,
        .imul_rax_rsp,
        .add_stack_disp8_eax,
        .add_stack_disp8_rax,
        .add_stack_disp32_eax,
        .add_stack_disp32_rax,
        .push_stack_disp8,
        .push_stack_disp32,
        .indirect_call_stack,
        .spill_arg_rsp,
        .spill_arg64_rsp,
        .reload_arg_rsp,
        .reload_arg64_rsp,
        .spill_xmm32_rsp,
        .reload_xmm32_rsp,
        .spill_xmm64_rsp,
        .reload_xmm64_rsp,
        .spill_xmm128_rsp,
        .reload_xmm128_rsp,
        .spill_xmm128ps_rsp,
        .reload_xmm128ps_rsp,
        .spill_eax_rsp,
        .reload_rsp_eax,
        .spill_rax_rsp,
        .reload_rsp_rax,
        .load_stack_disp8_eax,
        .load_stack_disp32_eax,
        .load_stack_rcx4_disp8_eax,
        .load_stack_rcx4_disp32_eax,
        .load_stack_disp8_rax,
        .load_stack_disp32_rax,
        .load_stack_disp8_u8_eax,
        .load_stack_disp32_u8_eax,
        .load_stack_disp8_u16_eax,
        .load_stack_disp32_u16_eax,
        .load_stack_disp8_xmm0,
        .load_stack_disp32_xmm0,
        .load_stack_disp8_xmm0_f32,
        .load_stack_disp32_xmm0_f32,
        .load_stack_disp8_xmm,
        .load_stack_disp32_xmm,
        .load_stack_disp8_xmm_f32,
        .load_stack_disp32_xmm_f32,
        .load_stack_disp8_arg32,
        .load_stack_disp8_arg64,
        .load_stack_disp32_arg32,
        .load_stack_disp32_arg64,
        .store_eax_stack_disp8,
        .store_eax_stack_disp32,
        .store_al_stack_disp8,
        .store_al_stack_disp32,
        .store_eax_stack_rcx4_disp8,
        .store_eax_stack_rcx4_disp32,
        => true,
        else => false,
    };
}

/// All admitted fixed operands are single register/memory instructions.
/// Retain their encoded length so branch, relocation, and line-table offsets
/// remain identical to the size computed by the typed instruction.
pub fn useFrameBase(inst: Inst, encoded: []u8) !void {
    if (!fixedOperand(inst)) return;
    if (inst == .mov_rsp_arg64 or inst == .mov_rsp_rdi) {
        if (encoded.len != 3 or encoded[1] != 0x89 or encoded[2] & 0xf8 != 0xe0)
            return error.InvalidDynamicFrameOperand;
        encoded[2] |= 8;
        return;
    }
    var i: usize = 0;
    while (i < encoded.len and switch (encoded[i]) {
        0x40...0x4f, 0x66, 0xf2, 0xf3 => true,
        else => false,
    }) i += 1;
    if (i >= encoded.len) return error.InvalidDynamicFrameOperand;
    i += if (encoded[i] == 0x0f) @as(usize, 2) else 1;
    if (i + 1 >= encoded.len or encoded[i] & 7 != 4 or encoded[i + 1] & 7 != 4)
        return error.InvalidDynamicFrameOperand;
    switch (encoded[i] >> 6) {
        1, 2 => encoded[i + 1] |= 1, // SIB base RBP with the existing displacement.
        0 => {
            if (encoded[i + 1] != 0x24) return error.InvalidDynamicFrameOperand;
            // RBP without an index requires an explicit displacement byte.
            // Drop the unused SIB to make room for that zero displacement.
            encoded[i] = (encoded[i] & 0x38) | 0x45;
            encoded[i + 1] = 0;
        },
        else => return error.InvalidDynamicFrameOperand,
    }
}

pub fn size(op: Inst) u32 {
    return switch (op) {
        .vla_frame_enter, .vla_frame_leave => 11,
        .vla_save_rax, .vla_restore_rax => 3,
        .vla_allocate_rax => |v| @as(u32, allocation.len) + @as(u32, if (v.count32) 2 else 0),
        else => unreachable,
    };
}

// RAX is the unsigned count on entry and the stack address on exit. R11
// holds the aligned target. Reads touch every crossed page before any call.
const allocation = [_]u8{
    0x48, 0x85, 0xc0, // test %rax,%rax
    0x78, 0, // js bad
    0x48, 0x69, 0xc0, 0, 0, 0, 0, // imul $stride,%rax,%rax
    0x70, 0, // jo bad
    0x49, 0x89, 0xe3, // mov %rsp,%r11
    0x49, 0x29, 0xc3, // sub %rax,%r11
    0x72, 0, // jb bad
    0x49, 0x81, 0xe3, 0, 0, 0, 0, // and $-alignment,%r11
    0x48, 0x89, 0xe0, // loop: mov %rsp,%rax
    0x4c, 0x29, 0xd8, // sub %r11,%rax
    0x48, 0x3d, 0, 0x10, 0, 0, // cmp $4096,%rax
    0x72, 13, // jb done
    0x48, 0x81, 0xec, 0, 0x10, 0, 0, // sub $4096,%rsp
    0xf6, 0x04, 0x24, 0, // testb $0,(%rsp)
    0xeb, 0xe5, // jmp loop
    0x4c, 0x89, 0xdc, // done: mov %r11,%rsp
    0xf6, 0x04, 0x24, 0, // testb $0,(%rsp)
    0x48, 0x89, 0xe0, // mov %rsp,%rax
    0xeb, 2, // jmp next
    0x0f, 0x0b, // bad: ud2
};
pub fn encode(buf: *std.ArrayList(u8), a: std.mem.Allocator, op: Inst) !void {
    switch (op) {
        .vla_save_rax => try buf.appendSlice(a, &.{ 0x48, 0x89, 0xe0 }),
        .vla_restore_rax => try buf.appendSlice(a, &.{ 0x48, 0x89, 0xc4 }),
        .vla_frame_enter, .vla_frame_leave => |n| {
            const saving = op == .vla_frame_enter;
            if (!saving) try buf.appendSlice(a, &.{ 0x48, 0x89, 0xec });
            try buf.appendSlice(a, &.{ 0x48, if (saving) @as(u8, 0x89) else 0x8b, 0xac, 0x24 });
            var disp: [4]u8 = undefined;
            std.mem.writeInt(u32, &disp, n - 8, .little);
            try buf.appendSlice(a, &disp);
            if (saving) try buf.appendSlice(a, &.{ 0x48, 0x89, 0xe5 });
        },
        .vla_allocate_rax => |v| {
            if (v.count32) try buf.appendSlice(a, &.{ 0x89, 0xc0 });
            var bytes = allocation;
            inline for (.{ 4, 13, 21 }) |p| bytes[p] = @intCast(bytes.len - 2 - (p + 1));
            std.mem.writeInt(u32, bytes[8..12], v.element_size, .little);
            std.mem.writeInt(u32, bytes[25..29], 0 -% v.alignment, .little);
            try buf.appendSlice(a, &bytes);
        },
        else => unreachable,
    }
}

pub fn assembly(w: anytype, op: Inst) !void {
    switch (op) {
        .vla_frame_enter => |n| try w.print("\tmovq %rbp, {d}(%rsp)\n\tmovq %rsp, %rbp\n", .{n - 8}),
        .vla_frame_leave => |n| try w.print("\tmovq %rbp, %rsp\n\tmovq {d}(%rsp), %rbp\n", .{n - 8}),
        .vla_save_rax => try w.writeAll("\tmovq %rsp, %rax\n"),
        .vla_restore_rax => try w.writeAll("\tmovq %rax, %rsp\n"),
        .vla_allocate_rax => |v| {
            if (v.count32) try w.writeAll("\tmovl %eax, %eax\n");
            try w.print("\ttestq %rax,%rax\n\tjs 3f\n\timulq ${d},%rax,%rax\n\tjo 3f\n\tmovq %rsp,%r11\n\tsubq %rax,%r11\n\tjb 3f\n\tandq $-{d},%r11\n", .{ v.element_size, v.alignment });
            try w.writeAll("1:\n\tmovq %rsp,%rax\n\tsubq %r11,%rax\n\tcmpq $4096,%rax\n\tjb 2f\n\tsubq $4096,%rsp\n\ttestb $0,(%rsp)\n\tjmp 1b\n2:\n\tmovq %r11,%rsp\n\ttestb $0,(%rsp)\n\tmovq %rsp,%rax\n\tjmp 4f\n3:\n\tud2\n4:\n");
        },
        else => unreachable,
    }
}

test "dynamic frame memory addressing retains the exact instruction extent" {
    var zero = [_]u8{ 0x48, 0x8b, 0x04, 0x24 };
    try useFrameBase(.{ .load_stack_disp8_rax = 0 }, &zero);
    try std.testing.expectEqualSlices(u8, &.{ 0x48, 0x8b, 0x45, 0 }, &zero);
    var indexed = [_]u8{ 0x8b, 0x84, 0x8c, 0x24, 0, 0, 0 };
    try useFrameBase(.{ .load_stack_rcx4_disp32_eax = 36 }, &indexed);
    try std.testing.expectEqualSlices(u8, &.{ 0x8b, 0x84, 0x8d, 0x24, 0, 0, 0 }, &indexed);
    var reg = [_]u8{ 0x49, 0x89, 0xe1 };
    try useFrameBase(.{ .mov_rsp_arg64 = .r9 }, &reg);
    try std.testing.expectEqualSlices(u8, &.{ 0x49, 0x89, 0xe9 }, &reg);
    var scratch = [_]u8{ 0x48, 0x83, 0xec, 8 };
    try useFrameBase(.sub_rsp_8, &scratch);
    try std.testing.expectEqualSlices(u8, &.{ 0x48, 0x83, 0xec, 8 }, &scratch);
}

test "dynamic frame allocation probes each complete page and the aligned bottom" {
    const a = std.testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    const op: Inst = .{ .vla_allocate_rax = .{ .alignment = 64, .element_size = 24, .count32 = true } };
    try encode(&bytes, a, op);
    try std.testing.expectEqual(size(op), bytes.items.len);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 0xc0 }, bytes.items[0..2]);
    const body = bytes.items[2..];
    try std.testing.expectEqual(@as(u32, 24), std.mem.readInt(u32, body[8..12], .little));
    try std.testing.expectEqual(@as(i32, -64), std.mem.readInt(i32, body[25..29], .little));
    inline for (.{ 4, 13, 21 }) |disp| try std.testing.expectEqual(body.len - 2, disp + 1 + @as(usize, body[disp]));
    try std.testing.expectEqualSlices(u8, &.{ 0x0f, 0x0b }, body[body.len - 2 ..]);
}
