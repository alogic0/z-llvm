//! SysV x86-64 Linux uses a thread-local canary at FS:40 on GNU and musl.
const std = @import("std");
const machine = @import("machine.zig");

pub const failure_symbol = "__stack_chk_fail";
// MOV %fs:40, %r11. R11 is outside the SysV integer argument and return lanes.
const load_tls = [_]u8{ 0x64, 0x4c, 0x8b, 0x1c, 0x25, 40, 0, 0, 0 };
const slot_op_len = 8; // REX + opcode + ModR/M + SIB + disp32
pub const save_size = load_tls.len + slot_op_len;
pub const failure_relocation_offset = save_size + 3;
pub const check_size = save_size + 2 + 5 + 2;

pub fn encode(bytes: *std.ArrayList(u8), a: std.mem.Allocator, offset: u32, check: bool) !void {
    try bytes.appendSlice(a, &load_tls);
    // store R11 to the frame or compare the frame with R11
    try bytes.appendSlice(a, &.{ 0x4c, if (check) @as(u8, 0x39) else 0x89, 0x9c, 0x24 });
    var disp: [4]u8 = undefined;
    std.mem.writeInt(u32, &disp, offset, .little);
    try bytes.appendSlice(a, &disp);
    // JE skips CALL __stack_chk_fail@PLT and UD2 if guard values match.
    if (check) try bytes.appendSlice(a, &.{ 0x74, 7, 0xe8, 0, 0, 0, 0, 0x0f, 0x0b });
}

pub fn writeAssembly(w: anytype, offset: u32, check: bool) !void {
    try w.writeAll("\tmovq %fs:40, %r11\n");
    try w.print("\t{s} %r11, {d}(%rsp)\n", .{ if (check) "cmpq" else "movq", offset });
    if (check) try w.writeAll("\tje 1f\n\tcall __stack_chk_fail@PLT\n\tud2\n1:\n");
}

/// Verify the protected frame is actually present on the selected machine body.
/// Every externally transferring return must have its check before the matching
/// restoration. Shared epilogues are validated at their terminal transfer.
pub fn verifyExits(function: machine.MachineFunction) !void {
    var saved: ?u32 = null;
    const ops = function.instructions.items;
    for (ops, 0..) |op, i| switch (op) {
        .stack_guard_save => |slot| {
            if (saved != null or slot % 8 != 0 or slot > std.math.maxInt(i32) - 8)
                return error.InvalidStackGuardSlot;
            // The frame save dominates all C body blocks. The only prefix is
            // stack allocation, including the page touches for larger frames.
            for (ops[0..i]) |prefix| switch (prefix) {
                .sub_rsp_8, .sub_rsp_24, .sub_rsp_40, .sub_rsp_56, .sub_rsp_imm8, .sub_rsp_imm32 => {},
                .push_imm32 => |value| if (value != 0) return error.InvalidStackGuardPrologue,
                else => return error.InvalidStackGuardPrologue,
            };
            saved = slot;
        },
        .stack_guard_check => |slot| {
            if (saved == null or saved.? != slot) return error.MissingStackGuardSlot;
        },
        // These specialized machine operations contain their own return or
        // stack transfer. A generic guarded frame cannot own their epilogues.
        .linux_clone_trampoline,
        .base64_decode4_from_table_rax,
        .mulo_limb64_rdi_rsi_rdx_cl_r8w_al,
        .byteswap_limb64_rdi_rsi_dl_cx,
        .shr_limb64_rdi_rsi_dx_cl_r8w,
        .shlo_limb64_rdi_rsi_dx_cl_r8w_al,
        .not_limb64_rdi_rsi_dl_cx,
        .bitwise_limb64_rdi_rsi_rdx_cx,
        .cmp_limb64_rdi_rsi_dl_cx_ax,
        .overflow_limb64_rdi_rsi_rdx_cl_r8w_al,
        .bitreverse_limb64_rdi_rsi_dl_cx,
        .popcount_limb64_rdi_si_ax,
        .ctz_limb64_rdi_si_ax,
        .clz_limb64_rdi_si_ax,
        .udivei4_after_memset,
        .umodei5_after_memcpy,
        => return error.UnsupportedStackGuardExit,
        .ret, .tail_jump_rax, .direct_jump => {
            const slot = saved orelse return error.MissingStackGuardSlot;
            if (i < 2 or ops[i - 2] != .stack_guard_check or ops[i - 2].stack_guard_check != slot)
                return error.UnguardedStackReturn;
            const restore: u32 = switch (ops[i - 1]) {
                .add_rsp_8 => 8,
                .add_rsp_24 => 24,
                .add_rsp_40 => 40,
                .add_rsp_56 => 56,
                .add_rsp_imm8 => |size| size,
                .add_rsp_imm32 => |size| size,
                else => return error.UnguardedStackReturn,
            };
            if (restore != slot + @as(u32, if (function.has_dynamic_stack) 24 else 8)) return error.InvalidStackGuardSlot;
        },
        else => {},
    };
    if (saved == null) return error.MissingStackGuardSlot;
}

test "guarded C frame requires matching protected ordinary and tail exits" {
    const a = std.testing.allocator;
    var body = machine.MachineFunction.init("checked", .void);
    defer body.deinit(a);
    try body.instructions.appendSlice(a, &.{
        .sub_rsp_24, .{ .stack_guard_save = 16 }, .{ .stack_guard_check = 16 }, .add_rsp_24, .ret,
    });
    for ([_]machine.Instruction{ .ret, .tail_jump_rax, .{ .direct_jump = "other" } }) |transfer| {
        body.instructions.items[4] = transfer;
        try verifyExits(body);
        body.instructions.items[2] = .{ .stack_guard_check = 8 };
        try std.testing.expectError(error.MissingStackGuardSlot, verifyExits(body));
        body.instructions.items[2] = .pause;
        try std.testing.expectError(error.UnguardedStackReturn, verifyExits(body));
        body.instructions.items[2] = .{ .stack_guard_check = 16 };
    }
    body.instructions.items[3] = .add_rsp_8;
    try std.testing.expectError(error.InvalidStackGuardSlot, verifyExits(body));
    body.instructions.items[4] = .linux_clone_trampoline;
    try std.testing.expectError(error.UnsupportedStackGuardExit, verifyExits(body));
}

test "guarded C frame follows the original function attribute group on supported Linux ABIs" {
    const ir = @import("../../ir.zig");
    const x86 = @import("../x86_64.zig");
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, "define i64 @marked(i64 %v) #0 {\nentry:\n ret i64 %v\n}\n" ++
        "define i64 @ordinary(i64 %v) {\nentry:\n ret i64 %v\n}\n" ++
        "attributes #0 = { sspreq }\n");
    defer module.deinit();
    try module.verify();
    const ctx: x86.ReadOnlyModuleContext = .{
        .globals = module.globals.items,
        .named_types = module.named_types.items,
        .target_datalayout = null,
        .functions = module.functions.items,
        .attribute_groups = module.attribute_groups.items,
        .stack_guards = true,
    };
    const options: x86.CodegenOptions = .{ .generic_cfg_selector = true, .module_context = &ctx };
    for ([_][]const u8{ "x86_64-unknown-linux-gnu", "x86_64-unknown-linux-musl" }) |triple| {
        var marked = try x86.lowerFunctionWithOptions(a, triple, module.functions.items[0], options);
        defer marked.deinit(a);
        try std.testing.expect(marked.requires_stack_guard);
        try verifyExits(marked);
        var ordinary = try x86.lowerFunctionWithOptions(a, triple, module.functions.items[1], options);
        defer ordinary.deinit(a);
        try std.testing.expect(!ordinary.requires_stack_guard);
        for (ordinary.instructions.items) |op| try std.testing.expect(op != .stack_guard_save and op != .stack_guard_check);
    }
}
