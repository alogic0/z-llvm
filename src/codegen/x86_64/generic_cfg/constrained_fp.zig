//! Preserve LLVM's constrained calls as calls through IR optimization. The
//! x86-64 selector emits the requested operation at the original instruction.
const std = @import("std");
const ir = @import("../../../ir.zig");
const fp = @import("composed_selector_fp.zig");
const convert = @import("composed_selector_conversion.zig");
const state = @import("composed_selector_state.zig");
const sysv = @import("../sysv_abi.zig");
const Selector = @import("composed_selector_state_data.zig").ComposedBlockSelector;
const Diagnostic = @import("inspection.zig").Diagnostic;
const prefix = "llvm.experimental.constrained.";
const Op = enum { fadd, fsub, fmul, fdiv, fptrunc, fpext, sitofp, uitofp, fptosi, fptoui, fcmp, fcmps };

pub fn isIntrinsic(name: []const u8) bool {
    return ir.identifiers.startsWith(name, prefix);
}

const Form = struct {
    op: Op,
    predicate: ?ir.FcmpPredicate = null,
};
fn scalar(ty: ir.Type) bool {
    return ty == .float or ty == .double;
}
fn integer(ty: ir.Type) bool {
    return ty == .int and (ty.int == 32 or ty.int == 64);
}
fn suffix(ty: ir.Type) []const u8 {
    return switch (ty) {
        .float => "f32",
        .double => "f64",
        .x86_fp80 => "f80",
        .int => if (ty.int == 32) "i32" else "i64",
        else => unreachable,
    };
}
fn metadata(arg: ir.CallArg) ![]const u8 {
    if (arg.ty != .metadata or arg.attrs != null or arg.value != .named) return error.InvalidConstrainedFpMetadata;
    const name = arg.value.named;
    if (!std.mem.startsWith(u8, name, "!\"") or !std.mem.endsWith(u8, name, "\"") or name.len < 4)
        return error.InvalidConstrainedFpMetadata;
    return name[2 .. name.len - 1];
}
fn decode(call: ir.CallInst) !Form {
    if (call.callee_value != null or call.callee_function_ty != null or call.raw_args != null or call.inline_asm != null or
        call.operand_bundle != null or (call.calling_conv != null and !std.mem.eql(u8, call.calling_conv.?, "ccc")))
        return error.InvalidConstrainedFpSignature;
    var envelope = call;
    if (call.attrs) |attrs| if (std.mem.eql(u8, attrs, "strictfp")) {
        envelope.attrs = null;
    };
    try sysv.rejectUnsupportedCallEnvelope(envelope);
    const args = call.args.items;
    if (args.len < 2) return error.InvalidConstrainedFpSignature;
    const exceptions = try metadata(args[args.len - 1]);
    if (!std.mem.eql(u8, exceptions, "fpexcept.strict") and !std.mem.eql(u8, exceptions, "fpexcept.maytrap") and !std.mem.eql(u8, exceptions, "fpexcept.ignore"))
        return error.UnsupportedConstrainedFpExceptions;
    // A canonical Builder emits unquoted intrinsic names. LLVM also permits
    // quoted or escaped versions. Match numeric types before making a suffix.
    const src = args[0].ty;
    var spelling: [100]u8 = undefined;
    inline for (@typeInfo(Op).@"enum".field_names) |op_name| {
        const op: Op = @field(Op, op_name);
        const compare = op == .fcmp or op == .fcmps;
        const arithmetic = op == .fadd or op == .fsub or op == .fmul or op == .fdiv;
        const input_count: usize = if (arithmetic or compare) 2 else 1;
        const rounded = arithmetic or op == .sitofp or op == .uitofp or op == .fptrunc;
        const valid = switch (op) {
            .fadd, .fsub, .fmul, .fdiv => (scalar(src) or src == .x86_fp80) and call.ret_ty.eql(src),
            .fcmp, .fcmps => (scalar(src) or src == .x86_fp80) and call.ret_ty.eql(.{ .int = 1 }),
            .fpext => (src == .float and call.ret_ty == .double) or (scalar(src) and call.ret_ty == .x86_fp80),
            .fptrunc => (src == .double and call.ret_ty == .float) or (src == .x86_fp80 and scalar(call.ret_ty)),
            .sitofp => integer(src) and (scalar(call.ret_ty) or call.ret_ty == .x86_fp80),
            .uitofp => integer(src) and scalar(call.ret_ty),
            .fptosi => (scalar(src) or src == .x86_fp80) and integer(call.ret_ty),
            .fptoui => scalar(src) and integer(call.ret_ty),
        };
        if (valid) {
            const name = if (arithmetic or compare)
                std.fmt.bufPrint(&spelling, prefix ++ op_name ++ ".{s}", .{suffix(src)}) catch unreachable
            else
                std.fmt.bufPrint(&spelling, prefix ++ op_name ++ ".{s}.{s}", .{ suffix(call.ret_ty), suffix(src) }) catch unreachable;
            if (ir.identifiers.eql(call.callee, name)) {
                if (args.len != input_count + @as(usize, if (rounded or compare) 2 else 1)) return error.InvalidConstrainedFpSignature;
                for (args[0..input_count]) |arg| {
                    if (!arg.ty.eql(src) or arg.abi_split_integer or arg.abi_x87_memory) return error.InvalidConstrainedFpSignature;
                    try sysv.rejectUnsupportedCallArgAttrs(arg);
                }
                if (rounded and !std.mem.eql(u8, try metadata(args[input_count]), "round.dynamic")) return error.UnsupportedConstrainedFpRounding;
                return .{ .op = op, .predicate = if (compare) ir.FcmpPredicate.parse(try metadata(args[input_count])) orelse
                    return error.UnsupportedConstrainedFpPredicate else null };
            }
        }
    }
    return error.UnsupportedConstrainedFpOperation;
}

pub fn inspect(call: ir.CallInst) ?Diagnostic {
    _ = decode(call) catch |err| return .{ .unsupported_instruction = @errorName(err) };
    if (hasExtendedOperand(call)) return .{ .unsupported_type = "constrained-fp-x87-abi" };
    return null;
}

fn binaryOp(op: Op) ir.BinaryOp {
    return switch (op) {
        .fadd => .fadd,
        .fsub => .fsub,
        .fmul => .fmul,
        .fdiv => .fdiv,
        else => unreachable,
    };
}

/// The x87 boundary runs after the optimizer. The metadata has already been
/// validated when it replaces a call with a private x87 stack operation.
pub fn extendedOperation(call: ir.CallInst) !?@FieldType(ir.Instruction, "kind") {
    if (!hasExtendedOperand(call) or !isIntrinsic(call.callee)) return null;
    const form = try decode(call);
    const operand = call.args.items[0];
    return switch (form.op) {
        .fadd, .fsub, .fmul, .fdiv => .{ .binary = .{ .ty = .x86_fp80, .op = binaryOp(form.op), .lhs = operand.value, .rhs = call.args.items[1].value, .abi_x87_operands = .constrained } },
        .fcmp, .fcmps => .{ .fcmp = .{ .operand_ty = .x86_fp80, .predicate = form.predicate.?, .lhs = operand.value, .rhs = call.args.items[1].value, .abi_x87_comparison = if (form.op == .fcmp) .quiet else .signaling } },
        .fpext, .fptrunc, .sitofp, .fptosi => .{ .cast = .{ .op = switch (form.op) {
            .fpext => .fpext,
            .fptrunc => .fptrunc,
            .sitofp => .sitofp,
            .fptosi => .fptosi,
            else => unreachable,
        }, .value = operand.value, .from_ty = operand.ty, .to_ty = call.ret_ty, .abi_x87_conversion = true } },
        else => unreachable,
    };
}

fn hasExtendedOperand(call: ir.CallInst) bool {
    return call.ret_ty == .x86_fp80 or (call.args.items.len != 0 and call.args.items[0].ty == .x86_fp80);
}

test "constrained scalar intrinsic requires exact rounded operation and metadata" {
    var args = [_]ir.CallArg{
        .{ .ty = .double, .value = .{ .named = "x" } },
        .{ .ty = .double, .value = .{ .named = "y" } },
        .{ .ty = .metadata, .value = .{ .named = "!\"round.dynamic\"" } },
        .{ .ty = .metadata, .value = .{ .named = "!\"fpexcept.strict\"" } },
    };
    var call: ir.CallInst = .{
        .ret_ty = .double,
        .callee = prefix ++ "fsub.f64",
        .args = .fromOwnedSlice(&args),
    };
    try std.testing.expectEqual(Op.fsub, (try decode(call)).op);
    call.callee = "\"\\6C" ++ "lvm.experimental.constrained.fcmp.f64\"";
    try std.testing.expect(isIntrinsic(call.callee));
    call.ret_ty = .{ .int = 1 };
    args[2].value = .{ .named = "!\"olt\"" };
    try std.testing.expectEqual(ir.FcmpPredicate.olt, (try decode(call)).predicate.?);
    args[2].value = .{ .named = "!\"not-a-predicate\"" };
    try std.testing.expectError(error.UnsupportedConstrainedFpPredicate, decode(call));
    call.callee = prefix ++ "fsub.f64";
    call.ret_ty = .double;
    args[2].value = .{ .named = "!\"round.upward\"" };
    try std.testing.expectError(error.UnsupportedConstrainedFpRounding, decode(call));
    args[2].value = .{ .named = "!\"round.dynamic\"" };
    args[3].value = .{ .named = "!\"unknown\"" };
    try std.testing.expectError(error.UnsupportedConstrainedFpExceptions, decode(call));
}
pub fn lower(selector: *Selector, result: ?[]const u8, call: ir.CallInst) !?Diagnostic {
    const form = decode(call) catch |err| return .{ .unsupported_instruction = @errorName(err) };
    if (hasExtendedOperand(call)) return .{ .unsupported_type = "constrained-fp-x87-abi" };
    const name = result orelse return .{ .unsupported_value = "missing-constrained-fp-result" };
    const a = call.args.items[0];
    const bits: u16 = if (a.ty == .float) 32 else 64;
    return switch (form.op) {
        .fadd, .fsub, .fmul, .fdiv => fp.lowerScalarArithmetic(selector, name, .{
            .op = binaryOp(form.op),
            .ty = a.ty,
            .lhs = a.value,
            .rhs = call.args.items[1].value,
        }, bits),
        .fcmp, .fcmps => fp.lowerScalarCompare(selector, name, .{
            .predicate = form.predicate.?,
            .operand_ty = a.ty,
            .lhs = a.value,
            .rhs = call.args.items[1].value,
        }, bits, if (form.op == .fcmps) .signaling else .quiet),
        .sitofp, .uitofp => convert.lowerIntToFpCast(selector, name, .{
            .op = if (form.op == .sitofp) .sitofp else .uitofp,
            .value = a.value,
            .from_ty = a.ty,
            .to_ty = call.ret_ty,
        }),
        .fpext, .fptrunc => fp.lowerFpCast(selector, name, .{
            .op = if (form.op == .fpext) .fpext else .fptrunc,
            .value = a.value,
            .from_ty = a.ty,
            .to_ty = call.ret_ty,
        }),
        .fptosi, .fptoui => blk: {
            const wide = call.ret_ty.int == 64;
            var definition = try state.AccumulatorDefinitionTransaction.begin(selector);
            defer definition.deinit();
            if (try definition.prepare(.clobber, .scratch_preferred)) |diag| break :blk diag;
            if (try fp.materializeFpValue(selector, a.value, .xmm0, bits)) |diag| break :blk diag;
            try selector.machine.instructions.append(selector.allocator, if (wide or form.op == .fptoui)
                .{ .cvtt_fp_xmm0_rax = .{ .double = bits == 64, .unsigned = form.op == .fptoui and wide } }
            else if (bits == 64) .cvttsd2si_xmm0_eax else .cvttss2si_xmm0_eax);
            if (!wide and form.op == .fptoui) try selector.machine.instructions.append(selector.allocator, .{ .and_eax_imm32 = -1 });
            try definition.define(name, if (wide) .fullRax() else .zeroExtending(32));
            try definition.commit();
            break :blk null;
        },
    };
}

test "constrained scalar keeps a discarded division before a signaling comparison" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\declare double @llvm.experimental.constrained.fdiv.f64(double, double, metadata, metadata)
        \\declare i1 @llvm.experimental.constrained.fcmps.f64(double, double, metadata, metadata)
        \\define i1 @probe(double %x, double %y) strictfp {
        \\entry:
        \\  %ignored = call double @llvm.experimental.constrained.fdiv.f64(double %x, double %y, metadata !"round.dynamic", metadata !"fpexcept.strict")
        \\  %cond = call i1 @llvm.experimental.constrained.fcmps.f64(double %x, double %y, metadata !"olt", metadata !"fpexcept.maytrap")
        \\  ret i1 %cond
        \\}
    );
    defer module.deinit();
    try module.verify();
    var machine = @import("../machine.zig").MachineFunction.init("probe", .{ .int = 1 });
    defer machine.deinit(std.testing.allocator);
    const selected = try @import("../generic_cfg_selector.zig").tryLower(std.testing.allocator, &machine, module.functions.items[0]);
    try std.testing.expectEqual(@import("inspection.zig").SelectionResult.selected, selected);
    try @import("../verify.zig").verifyFunction(machine);
    var divides: usize = 0;
    var compares: usize = 0;
    for (machine.instructions.items) |inst| switch (inst) {
        .divsd_xmm => divides += 1,
        .ucomisd => |cmp| {
            try std.testing.expectEqual(@as(usize, 1), divides);
            try std.testing.expect(cmp.signaling);
            compares += 1;
        },
        .direct_call => return error.UnexpectedLibraryCall,
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 1), compares);
}

test "constrained extended dso_local function preserves the native ST0 result" {
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a,
        \\target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
        \\target triple = "x86_64-unknown-linux5.10.0-musl"
        \\declare x86_fp80 @llvm.experimental.constrained.fadd.f80(x86_fp80,x86_fp80,metadata,metadata) #1
        \\define dso_local x86_fp80 @ldadd(x86_fp80 noundef %0, x86_fp80 noundef %1) local_unnamed_addr #0 {
        \\  %3 = tail call x86_fp80 @llvm.experimental.constrained.fadd.f80(x86_fp80 %0, x86_fp80 %1, metadata !"round.dynamic", metadata !"fpexcept.strict") #2
        \\  ret x86_fp80 %3
        \\}
        \\define dso_local void @discard(x86_fp80 noundef %0, x86_fp80 noundef %1) local_unnamed_addr #0 {
        \\  %3 = tail call x86_fp80 @llvm.experimental.constrained.fadd.f80(x86_fp80 %0, x86_fp80 %1, metadata !"round.dynamic", metadata !"fpexcept.strict") #2
        \\  ret void
        \\}
        \\attributes #0 = { strictfp }
        \\attributes #1 = { strictfp }
        \\attributes #2 = { strictfp }
    );
    defer module.deinit();
    try module.verify();
    const ctx: @import("../machine.zig").ReadOnlyModuleContext = .{
        .globals = module.globals.items,
        .named_types = module.named_types.items,
        .target_datalayout = module.target_datalayout,
    };
    var machine = @import("../machine.zig").MachineFunction.init("ldadd", .x86_fp80);
    defer machine.deinit(a);
    const selected = try @import("../generic_cfg_selector.zig").tryLowerWithContext(a, &machine, module.functions.items[0], &ctx);
    try std.testing.expectEqual(@import("inspection.zig").SelectionResult.selected, selected);
    try @import("../verify.zig").verifyFunction(machine);
    var discarded = @import("../machine.zig").MachineFunction.init("discard", .void);
    defer discarded.deinit(a);
    const selected_void = try @import("../generic_cfg_selector.zig").tryLowerWithContext(a, &discarded, module.functions.items[1], &ctx);
    try std.testing.expectEqual(@import("inspection.zig").SelectionResult.selected, selected_void);
    for (discarded.instructions.items) |inst| if (inst == .x87_binary_pop) {
        try std.testing.expect(inst.x87_binary_pop == .add);
        return;
    };
    return error.LostObservableArithmetic;
}

test "constrained extended cast and comparison keep exact overloads and exception metadata" {
    const expect = std.testing;
    var args = [_]ir.CallArg{
        .{ .ty = .x86_fp80, .value = .{ .named = "input" } },
        .{ .ty = .metadata, .value = .{ .named = "!\"round.dynamic\"" } },
        .{ .ty = .metadata, .value = .{ .named = "!\"fpexcept.strict\"" } },
        .{ .ty = .metadata, .value = .{ .named = "!\"fpexcept.strict\"" } },
    };
    var call: ir.CallInst = .{ .args = .fromOwnedSlice(args[0..3]), .callee = prefix ++ "fptrunc.f32.f80", .ret_ty = .float };
    try expect.expect((try extendedOperation(call)).?.cast.abi_x87_conversion);
    args[1].value.named = "!\"round.downward\"";
    try expect.expectError(error.UnsupportedConstrainedFpRounding, extendedOperation(call));
    args[1] = args[0];
    args[2].value.named = "!\"uno\"";
    call.args = .fromOwnedSlice(&args);
    call.ret_ty = .{ .int = 1 };
    call.callee = prefix ++ "fcmp.f80";
    const quiet = (try extendedOperation(call)).?.fcmp;
    try expect.expect(quiet.abi_x87_comparison == .quiet and quiet.predicate == .uno);
    call.callee = prefix ++ "fcmps.f80";
    try expect.expect((try extendedOperation(call)).?.fcmp.abi_x87_comparison == .signaling);
    call.callee = prefix ++ "fcmps.f64";
    try expect.expectError(error.UnsupportedConstrainedFpOperation, extendedOperation(call));
    call.callee = prefix ++ "fcmps.f80";
    args[2].value.named = "!\"unknown\"";
    try expect.expectError(error.UnsupportedConstrainedFpPredicate, extendedOperation(call));
}
