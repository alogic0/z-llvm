const std = @import("std");
const alias = @import("../analysis/alias.zig");
const cfg = @import("../analysis/cfg.zig");
const def_use = @import("../analysis/def_use.zig");
const dominator = @import("../analysis/dominator.zig");
const expression_key = @import("../analysis/expression_key.zig");
const fast_math = @import("../analysis/fast_math.zig");
const function_attrs = @import("../analysis/function_attrs.zig");
const memory_effect = @import("../analysis/memory_effect.zig");
const memory_ssa = @import("../analysis/memory_ssa.zig");
const ir = @import("../ir.zig");
const inst_simplify = @import("inst_simplify.zig");
const pass_manager = @import("../pass_manager.zig");

pub const pass: pass_manager.ModulePass = .{
    .name = "early-cse",
    .category = .canonicalization,
    .target_status = "LLVM-shaped algorithm subset",
    .upstream_owner = "llvm/lib/Transforms/Scalar/EarlyCSE.cpp",
    .run = run,
};

const AvailableInstruction = struct {
    block_index: usize,
    instruction_index: usize,
    hash: u64,
    instruction: ir.Instruction,
};

const AvailableStore = struct {
    ptr: ir.Value,
    ty: ir.Type,
    value: ir.Value,
};

fn run(module: *ir.Module, _: *pass_manager.Context) !pass_manager.PassResult {
    var changed = false;
    for (module.functions.items) |*function| {
        changed = try eliminateFunction(module.allocator, module.*, function) or changed;
    }
    return if (changed) .changed else .unchanged;
}

fn eliminateFunction(allocator: std.mem.Allocator, module: ir.Module, function: *ir.Function) !bool {
    var dom = try dominator.Dominators.build(allocator, function.*);
    defer dom.deinit();

    var aliases = std.StringHashMap(ir.Value).init(allocator);
    defer aliases.deinit();

    var available: std.ArrayList(AvailableInstruction) = .empty;
    defer available.deinit(allocator);

    var stores: std.ArrayList(AvailableStore) = .empty;
    defer stores.deinit(allocator);

    var memory = try memory_ssa.MemorySSA.build(allocator, module, function.*);
    defer memory.deinit();

    var graph = try cfg.Graph.build(allocator, function.*);
    defer graph.deinit();

    var changed = try visitBlock(allocator, module, function, dom, graph, memory.getWalker(), &aliases, &available, &stores, 0);
    ir.operands.resolveFunctionAliases(function, aliases);
    changed = try removeUnusedCseCandidates(allocator, module, function) or changed;
    return changed;
}

fn removeUnusedCseCandidates(allocator: std.mem.Allocator, module: ir.Module, function: *ir.Function) !bool {
    var uses = try def_use.UseCounts.collectFunction(allocator, function.*);
    defer uses.deinit();

    var changed = false;
    for (function.blocks.items) |*block| {
        for (block.instructions.items) |*instruction| {
            if (instruction.removed) continue;
            const result = instruction.result orelse continue;
            if (uses.isUsed(result) or !memory_effect.isSafeToDelete(instruction.*)) continue;
            if (isFpExpression(instruction.*)) continue;
            if (!isCseCandidate(module, instruction.*)) continue;
            instruction.removed = true;
            changed = true;
        }
    }
    return changed;
}

fn visitBlock(
    allocator: std.mem.Allocator,
    module: ir.Module,
    function: *ir.Function,
    dom: dominator.Dominators,
    graph: cfg.Graph,
    walker: memory_ssa.Walker,
    aliases: *std.StringHashMap(ir.Value),
    available: *std.ArrayList(AvailableInstruction),
    incoming_stores: *const std.ArrayList(AvailableStore),
    block_index: usize,
) !bool {
    const old_available_len = available.items.len;
    defer available.shrinkRetainingCapacity(old_available_len);
    // Stores are pruned and overwritten, so restoring only the length cannot
    // undo a child's mutations. Keep each dominator subtree's facts independent.
    var block_stores: std.ArrayList(AvailableStore) = .empty;
    defer block_stores.deinit(allocator);
    const predecessors = graph.predecessors(block_index);
    // A dominator's stores need not reach a join or loop header unchanged.
    // Inherit only across a direct, single-predecessor edge.
    if (predecessors.len == 1 and dom.immediateDominator(block_index) == predecessors[0]) {
        try block_stores.appendSlice(allocator, incoming_stores.items);
    }
    const stores = &block_stores;

    var changed = false;
    const block = &function.blocks.items[block_index];
    for (block.instructions.items, 0..) |*instruction, instruction_index| {
        instruction.mapOperands(aliases.*);
        if (instruction.removed) continue;

        if (simplifyMappedSelect(instruction.*)) |replacement| {
            instruction.removed = true;
            instruction.replacement = replacement;
            const result = instruction.result orelse return error.InstructionWithoutResult;
            try aliases.put(result, replacement);
            changed = true;
            continue;
        }

        if (forwardStoreToLoad(module, function.*, stores.items, instruction)) |replacement| {
            instruction.removed = true;
            instruction.replacement = replacement;
            const result = instruction.result orelse return error.InstructionWithoutResult;
            try aliases.put(result, replacement);
            changed = true;
            continue;
        }

        if (isCseCandidate(module, instruction.*)) {
            if (findAvailableEquivalent(module, function.*, walker, available.items, block_index, instruction_index, instruction.*)) |available_index| {
                const candidate = available.items[available_index];
                if (try removeUnusedLeader(allocator, function, graph, &available.items[available_index], block_index, instruction_index, instruction.*)) {
                    changed = true;
                    continue;
                }
                expression_key.intersectRetainedFpFlags(&function.blocks.items[candidate.block_index].instructions.items[candidate.instruction_index], instruction.*);
                available.items[available_index].instruction = function.blocks.items[candidate.block_index].instructions.items[candidate.instruction_index];
                instruction.removed = true;
                instruction.replacement = .{ .named = candidate.instruction.result orelse return error.InstructionWithoutResult };
                const result = instruction.result orelse return error.InstructionWithoutResult;
                try aliases.put(result, instruction.replacement.?);
                changed = true;
                continue;
            }

            try available.append(allocator, .{
                .block_index = block_index,
                .instruction_index = instruction_index,
                .hash = expression_key.hash(instruction.*),
                .instruction = instruction.*,
            });
        }

        try updateMemoryAvailability(allocator, module, function.*, stores, instruction.*);
    }

    if (block.terminator) |*terminator| switch (terminator.*) {
        .ret => |*ret| {
            if (ret.value) |value| ret.value = resolveValue(aliases.*, value);
        },
        .br => {},
        .@"unreachable" => {},
        .condbr => |*condbr| condbr.cond = resolveValue(aliases.*, condbr.cond),
        .indirectbr => |*indirectbr| indirectbr.addr = resolveValue(aliases.*, indirectbr.addr),
        .@"switch" => |*switch_term| {
            switch_term.cond = resolveValue(aliases.*, switch_term.cond);
            for (switch_term.cases.items) |*case| {
                case.value = resolveValue(aliases.*, case.value);
            }
        },
    };

    for (0..function.blocks.items.len) |child_index| {
        if (dom.immediateDominator(child_index) != block_index) continue;
        changed = try visitBlock(allocator, module, function, dom, graph, walker, aliases, available, stores, child_index) or changed;
    }

    return changed;
}

fn simplifyMappedSelect(instruction: ir.Instruction) ?ir.Value {
    return switch (instruction.kind) {
        .select => inst_simplify.simplify(instruction),
        .binary, .cast, .freeze, .icmp, .fcmp, .phi, .alloca, .load, .store, .atomicrmw, .cmpxchg, .fence, .extractelement, .insertelement, .shufflevector, .extractvalue, .insertvalue, .gep, .call => null,
    };
}

fn forwardStoreToLoad(module: ir.Module, function: ir.Function, stores: []const AvailableStore, instruction: *ir.Instruction) ?ir.Value {
    const load = switch (instruction.kind) {
        .load => |load| load,
        .binary, .cast, .freeze, .icmp, .fcmp, .select, .phi, .alloca, .store, .atomicrmw, .cmpxchg, .fence, .extractelement, .insertelement, .shufflevector, .extractvalue, .insertvalue, .gep, .call => return null,
    };
    if (load.attrs.isBarrier()) return null;

    var index = stores.len;
    while (index > 0) {
        index -= 1;
        const store = stores[index];
        if (!store.ty.eql(load.ty)) continue;
        if (alias.accessAliasInModule(module, function, store.ptr, store.ty, load.ptr, load.ty) != .must_alias) continue;
        return store.value;
    }
    return null;
}

fn updateMemoryAvailability(
    allocator: std.mem.Allocator,
    module: ir.Module,
    function: ir.Function,
    stores: *std.ArrayList(AvailableStore),
    instruction: ir.Instruction,
) !void {
    switch (instruction.kind) {
        .store => |store| {
            if (store.attrs.isBarrier()) {
                stores.clearRetainingCapacity();
                return;
            }
            pruneMayAliasStores(module, function, stores, store.ptr, store.ty);
            try stores.append(allocator, .{
                .ptr = store.ptr,
                .ty = store.ty,
                .value = store.value,
            });
        },
        .call => |call| switch (function_attrs.callMemoryEffect(module, call)) {
            .none, .readonly_load => {},
            .side_effect, .readonly_side_effect, .memory_write, .volatile_or_atomic_barrier, .unknown => stores.clearRetainingCapacity(),
        },
        .atomicrmw, .cmpxchg, .fence => stores.clearRetainingCapacity(),
        .load => |load| if (load.attrs.isBarrier()) stores.clearRetainingCapacity(),
        .binary, .cast, .freeze, .icmp, .fcmp, .select, .phi, .alloca, .gep, .extractelement, .insertelement, .shufflevector, .extractvalue, .insertvalue => {},
    }
}

fn pruneMayAliasStores(module: ir.Module, function: ir.Function, stores: *std.ArrayList(AvailableStore), ptr: ir.Value, ty: ir.Type) void {
    var index = stores.items.len;
    while (index > 0) {
        index -= 1;
        const store = stores.items[index];
        if (alias.accessAliasInModule(module, function, store.ptr, store.ty, ptr, ty) == .no_alias) continue;
        _ = stores.orderedRemove(index);
    }
}

fn findAvailableEquivalent(
    module: ir.Module,
    function: ir.Function,
    walker: memory_ssa.Walker,
    available: []const AvailableInstruction,
    block_index: usize,
    instruction_index: usize,
    instruction: ir.Instruction,
) ?usize {
    var index = available.len;
    while (index > 0) {
        index -= 1;
        const candidate = available[index];
        if (candidate.hash != expression_key.hash(instruction)) continue;
        if (!sameAvailableExpression(module, function, walker, candidate, block_index, instruction_index, instruction)) continue;
        return index;
    }
    return null;
}

fn sameAvailableExpression(
    module: ir.Module,
    function: ir.Function,
    walker: memory_ssa.Walker,
    candidate: AvailableInstruction,
    block_index: usize,
    instruction_index: usize,
    instruction: ir.Instruction,
) bool {
    if (candidate.instruction.kind == .load or instruction.kind == .load) {
        if (candidate.instruction.kind != .load or instruction.kind != .load) return false;
        const candidate_load = candidate.instruction.kind.load;
        const load = instruction.kind.load;
        if (!candidate_load.ty.eql(load.ty)) return false;
        if (alias.alias(function, candidate_load.ptr, load.ptr) != .must_alias) return false;
        return isSameMemoryGeneration(
            walker,
            .{ .block_index = candidate.block_index, .instruction_index = candidate.instruction_index },
            .{ .block_index = block_index, .instruction_index = instruction_index },
            load.ptr,
            load.ty,
        );
    }
    return expression_key.sameValueExpression(module, function, candidate.instruction, instruction);
}

fn removeUnusedLeader(
    allocator: std.mem.Allocator,
    function: *ir.Function,
    graph: cfg.Graph,
    available: *AvailableInstruction,
    block_index: usize,
    instruction_index: usize,
    instruction: ir.Instruction,
) !bool {
    const leader_result = available.instruction.result orelse return false;
    const current_result = instruction.result orelse return false;
    if (std.mem.eql(u8, leader_result, current_result)) return false;
    const same_block = available.block_index == block_index;
    if (same_block) {
        if (!isFpExpression(instruction)) return false;
    } else {
        if (available.instruction.kind != .load or instruction.kind != .load) return false;
        if (!isSimpleDiamondJoin(graph, available.block_index, block_index)) return false;
    }

    var uses = try def_use.UseCounts.collectFunction(allocator, function.*);
    defer uses.deinit();
    if (uses.isUsed(leader_result)) return false;

    var leader_instruction = &function.blocks.items[available.block_index].instructions.items[available.instruction_index];
    const current_instruction = &function.blocks.items[block_index].instructions.items[instruction_index];
    if (same_block) expression_key.intersectRetainedFpFlags(current_instruction, leader_instruction.*);
    leader_instruction.removed = true;
    available.instruction = current_instruction.*;
    available.block_index = block_index;
    available.instruction_index = instruction_index;
    available.hash = expression_key.hash(current_instruction.*);
    return true;
}

fn isSimpleDiamondJoin(graph: cfg.Graph, leader_block_index: usize, join_block_index: usize) bool {
    const successors = graph.successors(leader_block_index);
    if (successors.len != 2) return false;

    const predecessors = graph.predecessors(join_block_index);
    if (predecessors.len != successors.len) return false;

    for (successors) |successor| {
        const successor_successors = graph.successors(successor);
        if (successor_successors.len != 1 or successor_successors[0] != join_block_index) return false;

        var is_predecessor = false;
        for (predecessors) |predecessor| {
            if (predecessor == successor) {
                is_predecessor = true;
                break;
            }
        }
        if (!is_predecessor) return false;
    }

    return true;
}

fn isFpExpression(instruction: ir.Instruction) bool {
    return switch (instruction.kind) {
        .binary => |binary| isFpBinary(binary.op),
        .fcmp => true,
        .cast, .freeze, .icmp, .select, .phi, .alloca, .load, .store, .atomicrmw, .cmpxchg, .fence, .extractelement, .insertelement, .shufflevector, .extractvalue, .insertvalue, .gep, .call => false,
    };
}

fn isSameMemoryGeneration(walker: memory_ssa.Walker, earlier: memory_ssa.InstRef, later: memory_ssa.InstRef, ptr: ir.Value, ty: ir.Type) bool {
    return !walker.getClobberBetween(earlier, later, ptr, ty).found();
}

fn isCseCandidate(module: ir.Module, instruction: ir.Instruction) bool {
    if (!memory_effect.isSafeToDelete(instruction)) {
        const call = switch (instruction.kind) {
            .call => |call| call,
            .binary, .cast, .freeze, .icmp, .fcmp, .select, .phi, .alloca, .load, .store, .atomicrmw, .cmpxchg, .fence, .extractelement, .insertelement, .shufflevector, .extractvalue, .insertvalue, .gep => return false,
        };
        return call.ret_ty != .void and function_attrs.callMemoryEffect(module, call) == .none;
    }
    return switch (instruction.kind) {
        .binary => |binary| !isFpBinary(binary.op) or fast_math.allowFpValueNumbering(binary.fp_flags),
        .cast, .icmp, .load => true,
        .fcmp => |fcmp| fast_math.allowFpValueNumbering(fcmp.fp_flags),
        .freeze, .select, .phi, .alloca, .store, .atomicrmw, .cmpxchg, .fence, .extractelement, .insertelement, .shufflevector, .extractvalue, .insertvalue, .gep, .call => false,
    };
}

fn resolveValue(aliases: std.StringHashMap(ir.Value), value: ir.Value) ir.Value {
    return switch (value) {
        .int, .fp, .undef, .poison, .null_value, .zero_initializer, .vector, .constant_expr => value,
        .named => |name| aliases.get(name) orelse value,
    };
}

fn isFpBinary(op: ir.BinaryOp) bool {
    return op == .fadd or op == .fsub or op == .fmul or op == .fdiv or op == .frem;
}
