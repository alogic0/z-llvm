const std = @import("std");
const eflags = @import("composed_selector_eflags.zig");
const machine = @import("../machine.zig");
const selector_state = @import("composed_selector_state.zig");

test "EFLAGS compare to setcc has a reaching definition" {
    const instructions = [_]eflags.Instruction{
        .{ .cmp_eax_imm32 = 0 },
        .sete_eax,
        .ret,
    };
    try eflags.validateInstructions(std.testing.allocator, &instructions);
}

test "EFLAGS compare to conditional branch has a reaching definition" {
    const instructions = [_]eflags.Instruction{
        .{ .cmp_eax_imm32 = 0 },
        .{ .je = "done" },
        .{ .mov_imm_eax = 1 },
        .{ .label = "done" },
        .ret,
    };
    try eflags.validateInstructions(std.testing.allocator, &instructions);
}

test "EFLAGS consumer without definition is rejected" {
    const instructions = [_]eflags.Instruction{
        .sete_eax,
        .ret,
    };
    try std.testing.expectError(
        error.EflagsConsumerWithoutDefinition,
        eflags.validateInstructions(std.testing.allocator, &instructions),
    );
}

test "EFLAGS second definition while live is rejected" {
    var state: eflags.Liveness = .{};
    try state.apply(.definition);
    try std.testing.expectError(
        error.EflagsDefinitionOverwrittenWhileLive,
        state.apply(.definition),
    );
}

test "EFLAGS accumulator preparation clobber between definition and use is rejected" {
    var state: eflags.Liveness = .{};
    try state.apply(.definition);
    try std.testing.expectError(
        error.EflagsClobberedWhileLive,
        state.accumulatorPreparation(),
    );
}

test "EFLAGS preserving move between definition and use is accepted" {
    const instructions = [_]eflags.Instruction{
        .{ .cmp_eax_imm32 = 0 },
        .{ .mov_arg_arg = .{ .dst = .r8, .src = .r9 } },
        .sete_eax,
        .ret,
    };
    try eflags.validateInstructions(std.testing.allocator, &instructions);

    var state: eflags.Liveness = .{};
    const saved = state.snapshot();
    try state.apply(.definition);
    state.restore(saved);
    try state.validateSnapshot(saved);
}

test "production EFLAGS authority rejects incidental writes and second definitions before append" {
    var function = machine.MachineFunction.init("eflags-production-reject", .{ .int = 32 });
    defer function.deinit(std.testing.allocator);
    var selector = selector_state.ComposedBlockSelector.init(std.testing.allocator, &function);
    defer selector.deinit();

    try selector_state.emitEflagsInstruction(&selector, .{ .cmp_eax_imm32 = 0 }, .definition);
    const saved = selector.eflags.snapshot();
    try std.testing.expectError(
        error.EflagsClobberedWhileLive,
        selector_state.emitEflagsInstruction(&selector, .{ .add_eax_imm32 = 1 }, .write),
    );
    try std.testing.expectEqual(@as(usize, 1), function.instructions.items.len);
    try selector.eflags.validateSnapshot(saved);
    try std.testing.expectError(
        error.EflagsDefinitionOverwrittenWhileLive,
        selector_state.emitEflagsInstruction(&selector, .{ .cmp_eax_imm32 = 1 }, .definition),
    );
    try std.testing.expectEqual(@as(usize, 1), function.instructions.items.len);
    try selector.eflags.validateSnapshot(saved);
    try selector_state.emitEflagsInstruction(&selector, .sete_eax, .use);
}

test "intentional arithmetic definitions accept only compatible consumers" {
    const producers = [_]machine.Instruction{
        .{ .add_eax_imm32 = 1 },
        .{ .binary_arg_eax = .{ .op = .sub, .reg = .rcx } },
        .{ .imul_eax_arg32 = .rcx },
    };
    for (producers) |producer| {
        var function = machine.MachineFunction.init("eflags-overflow", .{ .int = 32 });
        defer function.deinit(std.testing.allocator);
        var selector = selector_state.ComposedBlockSelector.init(std.testing.allocator, &function);
        defer selector.deinit();
        try selector_state.emitEflagsDefinition(&selector, producer, .overflow);
        try selector_state.emitEflagsInstruction(&selector, .{ .jo = "overflow" }, .use);
        try std.testing.expectEqual(@as(usize, 2), function.instructions.items.len);
    }

    var function = machine.MachineFunction.init("eflags-incompatible", .{ .int = 32 });
    defer function.deinit(std.testing.allocator);
    var selector = selector_state.ComposedBlockSelector.init(std.testing.allocator, &function);
    defer selector.deinit();
    try selector_state.emitEflagsDefinition(&selector, .{ .add_eax_imm32 = 1 }, .overflow);
    const saved = selector.eflags.snapshot();
    try std.testing.expectError(
        error.EflagsIncompatibleConsumer,
        selector_state.emitEflagsInstruction(&selector, .setb_eax, .use),
    );
    try std.testing.expectEqual(@as(usize, 1), function.instructions.items.len);
    try selector.eflags.validateSnapshot(saved);
}

test "carry chains preserve intended links and reject incidental writes" {
    var function = machine.MachineFunction.init("eflags-carry", .{ .int = 64 });
    defer function.deinit(std.testing.allocator);
    var selector = selector_state.ComposedBlockSelector.init(std.testing.allocator, &function);
    defer selector.deinit();
    try selector_state.emitEflagsDefinition(&selector, .{ .add_arg64_rax = .rcx }, .carry);
    try selector_state.emitEflagsInstruction(&selector, .adc_rax_imm0, .use_and_definition);
    const linked = selector.eflags.snapshot();
    try std.testing.expectError(
        error.EflagsClobberedWhileLive,
        selector_state.emitEflagsInstruction(&selector, .{ .add_eax_imm32 = 1 }, .write),
    );
    try selector.eflags.validateSnapshot(linked);
    try selector_state.emitEflagsInstruction(&selector, .{ .sbb_arg64_rax = .rdx }, .use_and_clobber);
}

test "flags-preserving materialization remains valid and division cannot feed a consumer" {
    var function = machine.MachineFunction.init("eflags-preserve", .{ .int = 32 });
    defer function.deinit(std.testing.allocator);
    var selector = selector_state.ComposedBlockSelector.init(std.testing.allocator, &function);
    defer selector.deinit();
    try selector_state.emitEflagsInstruction(&selector, .{ .cmp_eax_imm32 = 0 }, .definition);
    try function.instructions.append(std.testing.allocator, .{ .spill_eax_rsp = .slot0 });
    try function.instructions.append(std.testing.allocator, .{ .reload_rsp_eax = .slot0 });
    try function.instructions.append(std.testing.allocator, .{ .mov_eax_to_arg = .rcx });
    try selector_state.emitEflagsInstruction(&selector, .sete_eax, .use);

    var division = machine.MachineFunction.init("eflags-div", .{ .int = 32 });
    defer division.deinit(std.testing.allocator);
    var div_selector = selector_state.ComposedBlockSelector.init(std.testing.allocator, &division);
    defer div_selector.deinit();
    try selector_state.emitEflagsInstruction(&div_selector, .{ .div_arg32 = .rcx }, .clobber);
    try std.testing.expectError(
        error.EflagsConsumerWithoutDefinition,
        selector_state.emitEflagsInstruction(&div_selector, .sete_eax, .use),
    );
    try std.testing.expectEqual(@as(usize, 1), division.instructions.items.len);
}

test "conditional branch validation covers fallthrough and target paths" {
    const valid = [_]eflags.Instruction{
        .{ .cmp_eax_imm32 = 0 },
        .{ .je = "taken" },
        .setne_eax,
        .{ .jmp = "done" },
        .{ .label = "taken" },
        .sete_eax,
        .{ .label = "done" },
        .ret,
    };
    try eflags.validateInstructions(std.testing.allocator, &valid);

    const clobbered_target = [_]eflags.Instruction{
        .{ .cmp_eax_imm32 = 0 },
        .{ .je = "taken" },
        .setne_eax,
        .{ .jmp = "done" },
        .{ .label = "taken" },
        .{ .div_arg32 = .rcx },
        .sete_eax,
        .{ .label = "done" },
        .ret,
    };
    try std.testing.expectError(
        error.EflagsClobberedWhileLive,
        eflags.validateInstructions(std.testing.allocator, &clobbered_target),
    );

    const definition_free_predecessor = [_]eflags.Instruction{
        .{ .jmp = "consume" },
        .{ .label = "defined" },
        .{ .cmp_eax_imm32 = 0 },
        .{ .jmp = "consume" },
        .{ .label = "consume" },
        .sete_eax,
        .ret,
    };
    try std.testing.expectError(
        error.EflagsConsumerWithoutDefinition,
        eflags.validateInstructions(std.testing.allocator, &definition_free_predecessor),
    );
}

fn indexedWindow(prefix: []const eflags.Instruction) [64]eflags.Instruction {
    var instructions: [64]eflags.Instruction = @splat(.ret);
    @memcpy(instructions[0..prefix.len], prefix);
    inline for (0..20) |i| {
        instructions[32 + i] = .{ .label = std.fmt.comptimePrint("other-{d}", .{i}) };
    }
    return instructions;
}

test "EFLAGS indexed lookup keeps the first byte spelling, including on allocation failure" {
    const allocator = std.testing.allocator;
    const first = try allocator.dupe(u8, "L\x00a");
    defer allocator.free(first);
    const second = try allocator.dupe(u8, first);
    defer allocator.free(second);
    const target = try allocator.dupe(u8, first);
    defer allocator.free(target);
    const code = indexedWindow(&.{
        .{ .jmp = target }, .{ .label = first }, .ret, .{ .label = second }, .sete_eax, .ret,
    });
    var counted = std.testing.FailingAllocator.init(allocator, .{});
    try eflags.validateInstructions(counted.allocator(), &code);
    // The three dataflow arrays precede the single optional index allocation.
    try std.testing.expectEqual(@as(usize, 4), counted.allocations);
    try std.testing.expectEqual(counted.allocated_bytes, counted.freed_bytes);
    for (0..counted.allocations) |i| {
        var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = i });
        const outcome = eflags.validateInstructions(failing.allocator(), &code);
        if (i < 3) try std.testing.expectError(error.OutOfMemory, outcome) else try outcome;
        try std.testing.expect(failing.has_induced_failure);
        try std.testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
    }
}

test "EFLAGS label index returns fixed-buffer capacity to the next validation" {
    const first = indexedWindow(&.{ .{ .jmp = "L" }, .{ .label = "L" }, .ret, .{ .label = "L" }, .sete_eax, .ret });
    const second: [512]eflags.Instruction = @splat(.ret);
    for ([_]usize{ 0, 1, 3 }) |offset| {
        var buffer: [2048]u8 align(16) = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&buffer);
        const allocator = fixed.allocator();
        _ = try allocator.alloc(u8, offset);
        try eflags.validateInstructions(allocator, &first);
        try std.testing.expectEqual(offset, fixed.end_index);
        try eflags.validateInstructions(allocator, &second);
        try std.testing.expectEqual(offset, fixed.end_index);
    }
    var odd: [33]eflags.Instruction = @splat(.ret);
    odd[0] = .{ .jmp = "L" };
    odd[1] = .{ .label = "L" };
    var small_buffer: [384]u8 align(8) = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&small_buffer);
    try eflags.validateInstructions(fixed.allocator(), &odd);
    try std.testing.expectEqual(@as(usize, 0), fixed.end_index);
    try eflags.validateInstructions(fixed.allocator(), second[0..96]);
    try std.testing.expectEqual(@as(usize, 0), fixed.end_index);
}

test "EFLAGS indexed indirect targets retain short circuit and diagnostic order" {
    for ([_]bool{ false, true }) |missing_first| {
        const targets: []const []const u8 = if (missing_first) &.{ "missing", "L" } else &.{ "L", "missing" };
        const code = indexedWindow(&.{
            .ret, .{ .indirect_jump = .{ .reg = .rcx, .targets = targets } }, .{ .label = "L" }, .sete_eax, .ret,
        });
        var counted = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        const result = eflags.validateInstructions(counted.allocator(), &code);
        if (missing_first) try std.testing.expectError(error.EflagsUnknownBranchTarget, result) else try result;
        try std.testing.expect(counted.allocations > 3);
        try std.testing.expectEqual(counted.allocated_bytes, counted.freed_bytes);
    }

    const missed = indexedWindow(&.{ .ret, .{ .jmp = "missing" } });
    const clobber = indexedWindow(&.{ .sete_eax, .{ .div_arg32 = .rcx }, .{ .je = "missing" }, .sete_eax, .ret });
    const forward_miss = indexedWindow(&.{ .{ .cmp_eax_imm32 = 0 }, .{ .je = "missing" }, .sete_eax, .ret });
    for (1..3) |i| {
        var reverse = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = i });
        try std.testing.expectError(error.EflagsUnknownBranchTarget, eflags.validateInstructions(reverse.allocator(), &missed));
        var ascending = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = i });
        try std.testing.expectError(error.EflagsClobberedWhileLive, eflags.validateInstructions(ascending.allocator(), &clobber));
        var forward = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = i });
        try std.testing.expectError(error.OutOfMemory, eflags.validateInstructions(forward.allocator(), &forward_miss));
    }
}
