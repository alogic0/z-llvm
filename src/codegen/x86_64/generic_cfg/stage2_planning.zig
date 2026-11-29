const std = @import("std");
const ir = @import("../../../ir.zig");
const cfg = @import("../../../analysis/cfg.zig");
const selector_types = @import("selector_types.zig");
const sysv_abi = @import("../sysv_abi.zig");

const ArgReg = selector_types.ArgReg;
const RegPair = selector_types.RegPair;
const XmmReg = selector_types.XmmReg;
const VirtualRegClass = selector_types.VirtualRegClass;
const VirtualRegMetadata = selector_types.VirtualRegMetadata;
const argRegIndex = selector_types.argRegIndex;
const selector_allocatable_pairs = selector_types.selector_allocatable_pairs;
const selector_allocatable_regs = selector_types.selector_allocatable_regs;
const selector_allocatable_xmm_regs = selector_types.selector_allocatable_xmm_regs;
const xmmRegIndex = selector_types.xmmRegIndex;

pub const StageTwoSummary = struct {
    blocks: usize,
    edges: usize,
    max_live_in: usize,
    max_live_out: usize,
    max_pressure: usize,
    no_spill_limit: usize,
    spill_slot_count: usize,
    spill_envelope_limit: usize,
    max_pressure_block: []const u8,
    max_pressure_boundary: []const u8,
    max_pressure_spill_slots_needed: usize,
    max_pressure_spill_slots_over_envelope: usize,
    first_exceeding_block: []const u8,
    first_exceeding_boundary: []const u8,
    first_exceeding_live_values: usize,
    first_exceeding_spill_slots_needed: usize,
    first_exceeding_spill_slots_over_envelope: usize,

    pub fn exceedsNoSpill(summary: StageTwoSummary) bool {
        return summary.max_pressure > summary.no_spill_limit;
    }

    pub fn exceedsSpillEnvelope(summary: StageTwoSummary) bool {
        // Diagnostic comparison with the minimum reserved spill area. Selection
        // uses the allocation plan's concrete, checked frame size instead.
        return summary.max_pressure > summary.spill_envelope_limit;
    }
};

const no_spill_register_values = 6;
const stage2_frame_slots = 32;
pub const stage2_spill_slots = stage2_frame_slots;
// Explicit private-graph resource ceiling; traversal storage uses actual sizes.
pub const stage2_max_blocks = 65_536;
pub fn analyzeStageTwoNoSpillEnvelope(allocator: std.mem.Allocator, function: ir.Function) !StageTwoSummary {
    var liveness = try buildStageTwoLiveness(allocator, function);
    defer liveness.deinit();
    return summarizeStageTwoPressure(allocator, function, liveness);
}

fn summarizeStageTwoPressure(allocator: std.mem.Allocator, function: ir.Function, liveness: StageTwoLiveness) !StageTwoSummary {
    var pressure_exempt_values = NameSet.init(allocator);
    defer pressure_exempt_values.deinit();
    try collectPressureExemptValues(&pressure_exempt_values, function);

    if (liveness.blocks.items.len == 0) {
        return .{
            .blocks = 0,
            .edges = 0,
            .max_live_in = 0,
            .max_live_out = 0,
            .max_pressure = 0,
            .no_spill_limit = no_spill_register_values,
            .spill_slot_count = stage2_spill_slots,
            .spill_envelope_limit = no_spill_register_values + stage2_spill_slots,
            .max_pressure_block = "-",
            .max_pressure_boundary = "-",
            .max_pressure_spill_slots_needed = 0,
            .max_pressure_spill_slots_over_envelope = 0,
            .first_exceeding_block = "-",
            .first_exceeding_boundary = "-",
            .first_exceeding_live_values = 0,
            .first_exceeding_spill_slots_needed = 0,
            .first_exceeding_spill_slots_over_envelope = 0,
        };
    }

    var max_live_in: usize = 0;
    var max_live_out: usize = 0;
    var max_pressure_block: []const u8 = "-";
    var max_pressure_boundary: []const u8 = "-";
    var max_pressure_seen: usize = 0;
    var first_exceeding_block: []const u8 = "-";
    var first_exceeding_boundary: []const u8 = "-";
    var first_exceeding_live_values: usize = 0;
    var pressure_summary = PressureSummaryState{};
    for (liveness.blocks.items, 0..) |block, block_index| {
        const live_in_count = block.live_in_count;
        const live_out_count = block.live_out.count();
        if (live_in_count > max_live_in) max_live_in = live_in_count;
        if (live_out_count > max_live_out) max_live_out = live_out_count;
        pressure_summary.record(block.name, "live_in", live_in_count);
        try collectIntraBlockPressure(allocator, &pressure_summary, function.blocks.items[block_index], block, pressure_exempt_values);
        pressure_summary.record(block.name, "live_out", live_out_count);
    }
    max_pressure_seen = pressure_summary.max_live_values;
    max_pressure_block = pressure_summary.max_block;
    max_pressure_boundary = pressure_summary.max_boundary;
    first_exceeding_block = pressure_summary.first_exceeding_block;
    first_exceeding_boundary = pressure_summary.first_exceeding_boundary;
    first_exceeding_live_values = pressure_summary.first_exceeding_live_values;
    const max_pressure = max_pressure_seen;
    const max_spill_slots_needed = stage2SpillSlotsNeeded(max_pressure);
    const first_exceeding_spill_slots_needed = stage2SpillSlotsNeeded(first_exceeding_live_values);
    return .{
        .blocks = liveness.blocks.items.len,
        .edges = liveness.edge_count,
        .max_live_in = max_live_in,
        .max_live_out = max_live_out,
        .max_pressure = max_pressure,
        .no_spill_limit = no_spill_register_values,
        .spill_slot_count = stage2_spill_slots,
        .spill_envelope_limit = no_spill_register_values + stage2_spill_slots,
        .max_pressure_block = max_pressure_block,
        .max_pressure_boundary = max_pressure_boundary,
        .max_pressure_spill_slots_needed = max_spill_slots_needed,
        .max_pressure_spill_slots_over_envelope = stage2SpillSlotsOverEnvelope(max_spill_slots_needed),
        .first_exceeding_block = first_exceeding_block,
        .first_exceeding_boundary = first_exceeding_boundary,
        .first_exceeding_live_values = first_exceeding_live_values,
        .first_exceeding_spill_slots_needed = first_exceeding_spill_slots_needed,
        .first_exceeding_spill_slots_over_envelope = stage2SpillSlotsOverEnvelope(first_exceeding_spill_slots_needed),
    };
}

const PressureSummaryState = struct {
    max_live_values: usize = 0,
    max_block: []const u8 = "-",
    max_boundary: []const u8 = "-",
    first_exceeding_block: []const u8 = "-",
    first_exceeding_boundary: []const u8 = "-",
    first_exceeding_live_values: usize = 0,

    fn record(summary: *PressureSummaryState, block: []const u8, boundary: []const u8, live_values: usize) void {
        if (live_values > summary.max_live_values or std.mem.eql(u8, summary.max_block, "-")) {
            summary.max_live_values = live_values;
            summary.max_block = block;
            summary.max_boundary = boundary;
        }
        if (summary.first_exceeding_live_values == 0 and live_values > no_spill_register_values + stage2_spill_slots) {
            summary.first_exceeding_block = block;
            summary.first_exceeding_boundary = boundary;
            summary.first_exceeding_live_values = live_values;
        }
    }
};

const PressurePoint = struct {
    boundary: []const u8,
    live_values: usize,
};

fn collectIntraBlockPressure(
    allocator: std.mem.Allocator,
    summary: *PressureSummaryState,
    ir_block: ir.BasicBlock,
    stage_block: StageTwoBlock,
    pressure_exempt_values: NameSet,
) !void {
    var live = NameSet.init(allocator);
    defer live.deinit();
    try unionSet(&live, stage_block.live_out);

    var reverse_points: std.ArrayList(PressurePoint) = .empty;
    defer reverse_points.deinit(allocator);

    if (ir_block.terminator) |terminator| {
        var terminator_uses = NameSet.init(allocator);
        defer terminator_uses.deinit();
        try collectTerminatorNamedUses(&terminator_uses, terminator, pressure_exempt_values);
        try unionSet(&live, terminator_uses);
        try reverse_points.append(allocator, .{ .boundary = "terminator", .live_values = live.count() });
    }

    var instruction_index = ir_block.instructions.items.len;
    while (instruction_index > 0) {
        instruction_index -= 1;
        const instruction = ir_block.instructions.items[instruction_index];
        if (instruction.removed) continue;
        if (instruction.result) |result| {
            if (!pressure_exempt_values.contains(result)) _ = live.remove(result);
        }
        if (instruction.kind != .phi) {
            var instruction_uses = NameSet.init(allocator);
            defer instruction_uses.deinit();
            try collectInstructionNamedUses(&instruction_uses, instruction, pressure_exempt_values);
            try unionSet(&live, instruction_uses);
        }
        try reverse_points.append(allocator, .{
            .boundary = instructionPressureBoundary(instruction),
            .live_values = live.count(),
        });
    }

    var pressure_index = reverse_points.items.len;
    while (pressure_index > 0) {
        pressure_index -= 1;
        const point = reverse_points.items[pressure_index];
        summary.record(ir_block.name, point.boundary, point.live_values);
    }
}

fn planningGraph(allocator: std.mem.Allocator, function: ir.Function) !cfg.Graph {
    return cfg.Graph.build(allocator, function) catch |err| {
        if (err == error.UnknownBlock or err == error.DuplicateBlock) return error.UnsupportedCodegenControlFlow;
        return err;
    };
}

fn buildStageTwoLiveness(allocator: std.mem.Allocator, function: ir.Function) !StageTwoLiveness {
    var graph = try planningGraph(allocator, function);
    defer graph.deinit();
    return buildStageTwoLivenessWithGraph(allocator, function, graph);
}

fn buildStageTwoLivenessWithGraph(allocator: std.mem.Allocator, function: ir.Function, graph: cfg.Graph) !StageTwoLiveness {
    var pressure_exempt_values = NameSet.init(allocator);
    defer pressure_exempt_values.deinit();
    try collectPressureExemptValues(&pressure_exempt_values, function);

    var blocks: std.ArrayList(StageTwoBlock) = .empty;
    errdefer {
        for (blocks.items) |*block| block.deinit();
        blocks.deinit(allocator);
    }

    for (function.blocks.items) |block| {
        try blocks.append(allocator, StageTwoBlock.init(allocator, block.name));
    }

    if (blocks.items.len != 0) {
        for (function.params.items) |param| {
            try blocks.items[0].defs.put(param.name, {});
        }
    }

    var edge_count: usize = 0;
    for (function.blocks.items, 0..) |block, block_index| {
        try collectBlockUsesAndDefs(&blocks.items[block_index], block, pressure_exempt_values);
        edge_count += graph.successors(block_index).len;
    }

    for (function.blocks.items) |block| {
        for (block.instructions.items) |instruction| {
            if (instruction.removed or instruction.kind != .phi) continue;
            const phi = instruction.kind.phi;
            for (phi.incoming.items) |incoming| {
                const predecessor_index = graph.blockIndex(incoming.block) orelse return error.UnsupportedCodegenControlFlow;
                try addNamedPressureUse(&blocks.items[predecessor_index].phi_out, incoming.value, pressure_exempt_values);
            }
        }
    }

    for (blocks.items) |*block| {
        try unionSet(&block.live_out, block.phi_out);
        try unionSet(&block.seed_in, block.uses);
        var phi_names = block.phi_out.keyIterator();
        while (phi_names.next()) |name| {
            if (!block.defs.contains(name.*)) try block.seed_in.put(name.*, {});
        }
        block.live_in_count = block.seed_in.count();
    }

    // Short graphs use the ordinary borrowed slices directly.
    var origins = if (blocks.items.len >= 64)
        OutgoingOrigins.init(allocator, blocks.items, graph)
    else
        null;
    if (origins) |*index| {
        defer index.deinit(allocator);
        try propagateLiveIn(allocator, blocks.items, graph, index);
    } else try propagateLiveIn(allocator, blocks.items, graph, {});

    return .{
        .allocator = allocator,
        .blocks = blocks,
        .edge_count = edge_count,
    };
}

// Each pending entry descends from one immutable seed slice. A destination
// never removes an OUT entry, so a second delivery of the same origin can
// reuse a successful lookup. Distinct seeds with equal bytes remain distinct
// here. Their first delivery still uses the map's canonical stored key.
const OutgoingOrigins = struct {
    names: [][]const u8,
    row_offsets: []u32,
    words: []u64,
    stride: usize,

    const absent = std.math.maxInt(u32);
    const budget = 4 * 1024 * 1024;

    fn init(a: std.mem.Allocator, blocks: []const StageTwoBlock, graph: cfg.Graph) ?OutgoingOrigins {
        if (blocks.len > budget / @sizeOf(u32)) return null;
        var names: usize = 0;
        var rows: usize = 0;
        for (blocks, 0..) |block, i| {
            names = std.math.add(usize, names, block.seed_in.count()) catch return null;
            if (graph.successors(i).len > 1) rows += 1;
        }
        const stride = planeStride(blocks.len, names, rows) orelse return null;

        const slices = a.alloc([]const u8, names) catch return null;
        const offsets = a.alloc(u32, blocks.len) catch {
            a.free(slices);
            return null;
        };
        const words = a.alloc(u64, rows * stride) catch {
            a.free(offsets);
            a.free(slices);
            return null;
        };
        @memset(words, 0);
        var next_row: usize = 0;
        for (offsets, 0..) |*offset, i| {
            offset.* = absent;
            if (graph.successors(i).len > 1) {
                offset.* = @intCast(next_row);
                next_row += stride;
            }
        }
        return .{ .names = slices, .row_offsets = offsets, .words = words, .stride = stride };
    }

    fn planeStride(blocks: usize, names: usize, rows: usize) ?usize {
        if (names == 0 or rows == 0 or blocks > budget / @sizeOf(u32)) return null;
        const after_offsets = budget - blocks * @sizeOf(u32);
        if (names > after_offsets / @sizeOf([]const u8)) return null;
        const word_budget = (after_offsets - names * @sizeOf([]const u8)) / @sizeOf(u64);
        const stride = 1 + (names - 1) / 64;
        return if (rows <= word_budget / stride) stride else null;
    }

    fn deinit(origins: *OutgoingOrigins, a: std.mem.Allocator) void {
        a.free(origins.words);
        a.free(origins.row_offsets);
        a.free(origins.names);
    }

    fn row(origins: *OutgoingOrigins, block: usize) ?[]u64 {
        const offset = origins.row_offsets[block];
        return if (offset == absent) null else origins.words[offset..][0..origins.stride];
    }

    fn foundOutgoing(bits: ?[]u64, id: u32, name: []const u8, out: *NameSet) !bool {
        const words = bits orelse return (try out.getOrPut(name)).found_existing;
        const word = &words[id / 64];
        const mask = @as(u64, 1) << @intCast(id % 64);
        // Even a duplicate can grow a full table. Keep its original rehash,
        // allocation failure handling and subsequent iteration order.
        if (word.* & mask != 0 and out.unmanaged.available != 0) return true;
        const found = (try out.getOrPut(name)).found_existing;
        word.* |= mask;
        return found;
    }
};

fn propagateLiveIn(allocator: std.mem.Allocator, blocks: []StageTwoBlock, graph: cfg.Graph, origins: anytype) !void {
    const indexed = @TypeOf(origins) != void;
    const Change = if (indexed) u32 else []const u8;
    const queued = try allocator.alloc(bool, blocks.len);
    defer allocator.free(queued);
    @memset(queued, true);
    var pending: std.ArrayList(usize) = .empty;
    defer pending.deinit(allocator);
    try pending.ensureTotalCapacity(allocator, blocks.len);
    for (0..blocks.len) |index| pending.appendAssumeCapacity(index);

    // Within this solve the graph, uses, defs and PHI contributions are fixed.
    // Keep the accumulated sets and send each new live-in name to predecessors
    // once, instead of rebuilding successor unions every time a block changes.
    const incoming_changes = try allocator.alloc(std.ArrayList(Change), blocks.len);
    defer allocator.free(incoming_changes);
    @memset(incoming_changes, .empty);
    defer for (incoming_changes) |*changes| changes.deinit(allocator);
    var next_origin: usize = 0;
    for (blocks, incoming_changes) |*block, *changes| {
        var names = block.seed_in.keyIterator();
        while (names.next()) |name| {
            if (indexed) {
                origins.names[next_origin] = name.*;
                try changes.append(allocator, @intCast(next_origin));
                next_origin += 1;
            } else try changes.append(allocator, name.*);
        }
    }
    while (pending.pop()) |index| {
        queued[index] = false;
        for (graph.predecessors(index)) |predecessor| {
            const block = &blocks[predecessor];
            const row = if (indexed) origins.row(predecessor) else {};
            for (incoming_changes[index].items) |change| {
                const name = if (indexed) origins.names[change] else change;
                const found = if (indexed)
                    try OutgoingOrigins.foundOutgoing(row, change, name, &block.live_out)
                else
                    (try block.live_out.getOrPut(name)).found_existing;
                if (found) continue;
                // A self-edge still needs its OUT contribution, but every
                // consumed name is already in its IN. Avoid mutating the
                // source batch (and invalidating its slice) while traversing.
                if (predecessor == index or block.defs.contains(name)) continue;
                // A propagated IN name already has an OUT entry. After a new
                // OUT insertion, only the fixed seed can already contain it.
                if (block.seed_in.contains(name)) continue;
                try incoming_changes[predecessor].append(allocator, change);
                block.live_in_count += 1;
                // Only IN growth affects predecessors. At most one queued
                // entry per block keeps the original queue capacity sufficient.
                if (!queued[predecessor]) {
                    queued[predecessor] = true;
                    pending.appendAssumeCapacity(predecessor);
                }
            }
        }
        incoming_changes[index].clearRetainingCapacity();
    }
}

fn stage2SpillSlotsNeeded(live_values: usize) usize {
    return if (live_values > no_spill_register_values) live_values - no_spill_register_values else 0;
}

fn stage2SpillSlotsOverEnvelope(spill_slots_needed: usize) usize {
    return if (spill_slots_needed > stage2_spill_slots) spill_slots_needed - stage2_spill_slots else 0;
}

pub fn stage2SpillReservedBytes() u32 {
    return @as(u32, stage2_frame_slots) * 8;
}

pub const NameSet = std.StringHashMap(void);

const StageTwoLiveness = struct {
    allocator: std.mem.Allocator,
    blocks: std.ArrayList(StageTwoBlock),
    edge_count: usize,

    fn deinit(liveness: *StageTwoLiveness) void {
        for (liveness.blocks.items) |*block| block.deinit();
        liveness.blocks.deinit(liveness.allocator);
    }
};

const StageTwoBlock = struct {
    name: []const u8,
    defs: NameSet,
    uses: NameSet,
    phi_out: NameSet,
    seed_in: NameSet,
    live_in_count: usize = 0,
    live_out: NameSet,

    fn init(allocator: std.mem.Allocator, name: []const u8) StageTwoBlock {
        return .{
            .name = name,
            .defs = NameSet.init(allocator),
            .uses = NameSet.init(allocator),
            .phi_out = NameSet.init(allocator),
            .seed_in = NameSet.init(allocator),
            .live_out = NameSet.init(allocator),
        };
    }

    fn deinit(block: *StageTwoBlock) void {
        block.defs.deinit();
        block.uses.deinit();
        block.phi_out.deinit();
        block.seed_in.deinit();
        block.live_out.deinit();
    }
};

// Used by exact-set checks. Only the count is needed by ordinary pressure
// analysis. Seed entries retain their original slices, including overlaps.
const IncomingKeys = struct {
    block: *const StageTwoBlock,
    seeds: NameSet.KeyIterator,
    outgoing: NameSet.KeyIterator,

    fn init(block: *const StageTwoBlock) IncomingKeys {
        return .{ .block = block, .seeds = block.seed_in.keyIterator(), .outgoing = block.live_out.keyIterator() };
    }

    fn next(it: *IncomingKeys) ?[]const u8 {
        if (it.seeds.next()) |key| return key.*;
        while (it.outgoing.next()) |key| {
            if (!it.block.defs.contains(key.*) and !it.block.seed_in.contains(key.*)) return key.*;
        }
        return null;
    }
};

fn containsIncoming(block: *const StageTwoBlock, name: []const u8) bool {
    return block.seed_in.contains(name) or (!block.defs.contains(name) and block.live_out.contains(name));
}

pub const SelectorValueInterval = struct {
    name: []const u8,
    class: VirtualRegClass,
    bits: u16,
    start: usize,
    end: usize,
    earliest_use: ?usize = null,
};

pub const ForwardValuePlan = struct {
    definition_position: usize,
    metadata: VirtualRegMetadata,
};

pub const PlannedValueAssignment = union(enum) {
    gpr32: ArgReg,
    gpr64: ArgReg,
    gpr128: RegPair,
    fp16: XmmReg,
    fp32: XmmReg,
    fp64: XmmReg,
    vector_xmm: XmmReg,
    stack_object,
    stack_pointer: ArgReg,
    spill: usize,
};

pub const SelectorAllocationPlan = struct {
    allocator: std.mem.Allocator,
    assignments: std.StringHashMap(PlannedValueAssignment),
    interval_ends: std.StringHashMap(usize),
    forward_values: std.StringHashMap(ForwardValuePlan),
    preservation_values: std.StringHashMap(void),
    block_indexes: cfg.BlockIndexes = .empty,
    spill_slots: usize = 0,
    preservation_spill_slots: usize = 0,
    max_active_values: usize = 0,

    pub fn init(allocator: std.mem.Allocator) SelectorAllocationPlan {
        return .{
            .allocator = allocator,
            .assignments = std.StringHashMap(PlannedValueAssignment).init(allocator),
            .interval_ends = std.StringHashMap(usize).init(allocator),
            .forward_values = std.StringHashMap(ForwardValuePlan).init(allocator),
            .preservation_values = std.StringHashMap(void).init(allocator),
        };
    }

    pub fn deinit(plan: *SelectorAllocationPlan) void {
        plan.block_indexes.deinit(plan.allocator);
        plan.preservation_values.deinit();
        plan.forward_values.deinit();
        plan.interval_ends.deinit();
        plan.assignments.deinit();
    }

    pub fn assignment(plan: SelectorAllocationPlan, name: []const u8) ?PlannedValueAssignment {
        return plan.assignments.get(name);
    }

    pub fn blockIndex(plan: SelectorAllocationPlan, name: []const u8) ?usize {
        return plan.block_indexes.get(name);
    }

    pub fn intervalEnd(plan: SelectorAllocationPlan, name: []const u8) ?usize {
        return plan.interval_ends.get(name);
    }

    pub fn forwardValue(plan: SelectorAllocationPlan, name: []const u8) ?ForwardValuePlan {
        return plan.forward_values.get(name);
    }
};

const ActiveAllocation = struct {
    end: usize,
    assignment: PlannedValueAssignment,
};

pub const SpillSlotAssignment = struct {
    base: usize,
    slots: usize,
};

pub fn buildSelectorAllocationPlan(allocator: std.mem.Allocator, function: ir.Function) !SelectorAllocationPlan {
    return buildSelectorAllocationPlanObserved(allocator, function, null);
}

/// Observe the exact private definition that lacks a register representation.
/// The ordinary plan and its failure remain unchanged when no observer is used.
pub fn buildSelectorAllocationPlanObserved(allocator: std.mem.Allocator, function: ir.Function, observer: ?*@import("rejection_observer.zig").Observer) !SelectorAllocationPlan {
    return buildSelectorAllocationPlanWithFrameLiveness(allocator, function, observer, null);
}

/// One CFG attempt owns these sets until its frame requests pressure or the attempt exits.
pub const FrameLiveness = struct {
    sets: ?StageTwoLiveness = null,

    pub fn deinit(saved: *FrameLiveness) void {
        if (saved.sets) |*live| live.deinit();
        saved.sets = null;
    }
};

pub fn framePressure(allocator: std.mem.Allocator, function: ir.Function, saved: ?*FrameLiveness) !StageTwoSummary {
    if (saved) |input| {
        if (input.sets) |live| {
            defer input.deinit();
            return summarizeStageTwoPressure(allocator, function, live);
        }
    }
    return analyzeStageTwoNoSpillEnvelope(allocator, function);
}

pub fn buildSelectorAllocationPlanWithFrameLiveness(allocator: std.mem.Allocator, function: ir.Function, observer: ?*@import("rejection_observer.zig").Observer, saved: ?*FrameLiveness) !SelectorAllocationPlan {
    var pressure_exempt_values = NameSet.init(allocator);
    defer pressure_exempt_values.deinit();
    try collectPressureExemptValues(&pressure_exempt_values, function);

    var intervals: std.ArrayList(SelectorValueInterval) = .empty;
    defer intervals.deinit(allocator);

    var interval_indexes = std.StringHashMap(usize).init(allocator);
    defer interval_indexes.deinit();

    var terminator_positions: std.ArrayList(usize) = .empty;
    defer terminator_positions.deinit(allocator);

    var preservation_barrier_positions: std.ArrayList(usize) = .empty;
    defer preservation_barrier_positions.deinit(allocator);
    var call_preparation_positions: std.ArrayList(usize) = .empty;
    defer call_preparation_positions.deinit(allocator);
    var store_positions: std.ArrayList(usize) = .empty;
    defer store_positions.deinit(allocator);
    var fixed_scalar_positions: std.ArrayList(usize) = .empty;
    defer fixed_scalar_positions.deinit(allocator);
    const FpWrite = struct { position: usize, name: []const u8 };
    var fixed_fp_writes: std.ArrayList(FpWrite) = .empty;
    defer fixed_fp_writes.deinit(allocator);

    var simple_loop_backedge_values = NameSet.init(allocator);
    defer simple_loop_backedge_values.deinit();
    const admit_simple_loop_forward_values = isExactEiScalarFamily(function);
    var incoming_integer_words: usize = 0;
    for (function.params.items) |param| {
        if (param.ty == .ptr) incoming_integer_words += 1;
        if (param.ty == .int) incoming_integer_words += if (param.ty.int > 64) @as(usize, 2) else 1;
    }

    var position: usize = 0;
    for (function.params.items) |param| {
        const metadata = selectorValueMetadata(param.ty) orelse {
            if (observer) |sink| try sink.reject(.{
                .function = function,
                .position = position,
                .tag = "unsupported_value",
                .detail = "stage2-unsupported-value",
                .parameter = param,
            });
            return error.UnsupportedCodegenValue;
        };
        try recordSelectorIntervalDef(allocator, &intervals, &interval_indexes, param.name, metadata, position);
    }

    var graph = try planningGraph(allocator, function);
    defer graph.deinit();
    position = 1;
    for (function.blocks.items) |block| {
        for (block.instructions.items) |instruction| {
            if (instruction.removed) continue;
            if (instruction.result) |result| {
                if (!pressure_exempt_values.contains(result)) {
                    const metadata = selectorInstructionResultMetadata(instruction) orelse {
                        if (observer) |sink| try sink.reject(.{
                            .function = function,
                            .position = position,
                            .tag = "unsupported_value",
                            .detail = "stage2-unsupported-value",
                            .definition = instruction,
                        });
                        return error.UnsupportedCodegenValue;
                    };
                    try recordSelectorIntervalDef(allocator, &intervals, &interval_indexes, result, metadata, position);
                }
            }
            if (instruction.kind == .call and callRequiresPreservationFrame(instruction.kind.call)) {
                try preservation_barrier_positions.append(allocator, position);
                const callee = instruction.kind.call.callee;
                if (!std.mem.startsWith(u8, callee, "llvm.") and !std.mem.eql(u8, callee, "zig.target.intByteSize"))
                    try call_preparation_positions.append(allocator, position);
            }
            // Dynamic array strides use a scaled-address action with fixed
            // scratch destinations. Values live across it can need spilling
            // even when the overall register pressure is low.
            if (instruction.kind == .gep and arrayStrideRequiresPreservationFrame(instruction.kind.gep)) {
                try preservation_barrier_positions.append(allocator, position);
            }
            // A widening writes a fixed pair which can still hold incoming
            // words. Let the existing frame allocator own the required homes.
            if (incoming_integer_words >= 4 and instruction.kind == .cast and
                instruction.kind.cast.op == .zext and instruction.kind.cast.from_ty.eql(.{ .int = 64 }) and instruction.kind.cast.to_ty.eql(.{ .int = 128 }))
                try preservation_barrier_positions.append(allocator, position);
            // Word compares and remainders use fixed scratch registers even
            // when their virtual intervals fit in the register budget. Keep
            // room for inputs that survive those physical register writes.
            if ((instruction.kind == .icmp and
                (instruction.kind.icmp.operand_ty.eql(.{ .int = 32 }) or
                    instruction.kind.icmp.operand_ty.eql(.{ .int = 64 }))) or
                (instruction.kind == .binary and
                    (instruction.kind.binary.op == .udiv or instruction.kind.binary.op == .urem)) or
                instruction.kind == .atomicrmw or instruction.kind == .cmpxchg)
                try fixed_scalar_positions.append(allocator, position);
            if (instruction.kind == .store) try store_positions.append(allocator, position);
            if (instruction.kind == .binary) {
                const binary = instruction.kind.binary;
                if ((binary.ty == .half or binary.ty == .float or binary.ty == .double) and binary.lhs == .named)
                    try fixed_fp_writes.append(allocator, .{ .position = position, .name = binary.lhs.named });
            }
            position += 1;
        }
        try terminator_positions.append(allocator, position);
        if (block.terminator != null) position += 1;
    }

    position = 1;
    for (function.blocks.items) |block| {
        for (block.instructions.items) |instruction| {
            if (instruction.removed) continue;
            var uses = NameSet.init(allocator);
            defer uses.deinit();
            if (instruction.kind == .phi) {
                if (admit_simple_loop_forward_values and isSimpleScalarSelfLoopPhi(block, instruction.kind.phi)) {
                    for (instruction.kind.phi.incoming.items) |incoming| {
                        if (!std.mem.eql(u8, incoming.block, block.name)) continue;
                        if (namedValue(incoming.value)) |name| try simple_loop_backedge_values.put(name, {});
                    }
                }
                for (instruction.kind.phi.incoming.items) |incoming| {
                    var incoming_use = NameSet.init(allocator);
                    defer incoming_use.deinit();
                    try addNamedPressureUse(&incoming_use, incoming.value, pressure_exempt_values);
                    const predecessor_index = graph.blockIndex(incoming.block) orelse return error.UnsupportedCodegenControlFlow;
                    try recordSelectorIntervalUses(intervals.items, interval_indexes, incoming_use, terminator_positions.items[predecessor_index]);
                }
            } else {
                try collectInstructionNamedUses(&uses, instruction, pressure_exempt_values);
                try recordSelectorIntervalUses(intervals.items, interval_indexes, uses, position);
            }
            position += 1;
        }
        if (block.terminator) |terminator| {
            var uses = NameSet.init(allocator);
            defer uses.deinit();
            try collectTerminatorNamedUses(&uses, terminator, pressure_exempt_values);
            try collectAggregateReturnLeafUses(&uses, function, terminator, pressure_exempt_values);
            try recordSelectorIntervalUses(intervals.items, interval_indexes, uses, position);
            position += 1;
        }
    }

    var cfg_liveness = try buildStageTwoLivenessWithGraph(allocator, function, graph);
    defer cfg_liveness.deinit();
    var fork_preservation_values = NameSet.init(allocator);
    defer fork_preservation_values.deinit();
    var fork_preservation_slots: usize = 0;
    for (cfg_liveness.blocks.items, 0..) |block, block_index| {
        try recordSelectorIntervalUses(intervals.items, interval_indexes, block.live_out, terminator_positions.items[block_index]);
        const forks = if (function.blocks.items[block_index].terminator) |term| switch (term) {
            .condbr, .@"switch", .indirectbr => true,
            else => false,
        } else false;
        if (!forks) continue;
        var slots: usize = 0;
        var live = block.live_out.keyIterator();
        while (live.next()) |name| {
            const index = interval_indexes.get(name.*) orelse continue;
            const interval = intervals.items[index];
            // ABI inputs already have stable incoming homes. A computed
            // scalar may still live in the accumulator; moving it lazily in
            // one successor cannot establish its home in another successor.
            if (interval.start == 0 or (interval.class != .gpr32 and interval.class != .gpr64)) continue;
            slots += selectorSpillSlotCount(interval);
            try fork_preservation_values.put(interval.name, {});
        }
        fork_preservation_slots = @max(fork_preservation_slots, slots);
    }

    var forward_values = std.StringHashMap(ForwardValuePlan).init(allocator);
    defer forward_values.deinit();
    var candidate_it = simple_loop_backedge_values.iterator();
    while (candidate_it.next()) |entry| {
        const index = interval_indexes.get(entry.key_ptr.*) orelse return error.UnsupportedCodegenValue;
        const interval = &intervals.items[index];
        const earliest_use = interval.earliest_use orelse continue;
        if (earliest_use >= interval.start) continue;
        try forward_values.put(interval.name, .{
            .definition_position = interval.start,
            .metadata = .{ .class = interval.class, .bits = interval.bits },
        });
        interval.start = earliest_use;
    }

    var plan = try allocateSelectorIntervals(allocator, intervals.items);
    errdefer plan.deinit();
    // Pressure-exempt values historically had no interval entry and were
    // therefore treated as unbounded-live. Preserve that behavior explicitly
    // so every address-dependency owner still has validated plan metadata.
    var exempt_it = pressure_exempt_values.iterator();
    while (exempt_it.next()) |entry| {
        try plan.interval_ends.put(entry.key_ptr.*, std.math.maxInt(usize));
    }
    var forward_it = forward_values.iterator();
    while (forward_it.next()) |entry| try plan.forward_values.put(entry.key_ptr.*, entry.value_ptr.*);
    try recordPreservationDemands(&plan, intervals.items, preservation_barrier_positions.items, .across_action);
    try recordPreservationDemands(&plan, intervals.items, call_preparation_positions.items, .call_arguments);
    // These actions preserve their actual clobbers on demand. Reserve space
    // without moving unaffected incoming arguments away from their ABI homes.
    try recordPreservationDemands(&plan, intervals.items, fixed_scalar_positions.items, .fixed_scalar);
    // Scalar FP arithmetic writes the LHS's physical XMM home before result
    // placement. A still-live LHS therefore needs a persistent spill even
    // when every virtual interval fits the register budget.
    for (fixed_fp_writes.items) |write| if (interval_indexes.get(write.name)) |index| {
        const interval = intervals.items[index];
        if (interval.end > write.position)
            plan.preservation_spill_slots = @max(plan.preservation_spill_slots, selectorSpillSlotCount(interval));
    };
    // Scalar results and their aliases may remain in RAX until their next use.
    // Stores also use RAX, so every instruction-produced scalar that survives
    // a store may need preservation even below peak register pressure.
    try recordPreservationDemands(&plan, intervals.items, store_positions.items, .store);
    // Let existing frame setup and CFG-boundary spilling establish persistent
    // homes before the fork. This fact is independent of operand spelling,
    // instruction order and which successor happens to be emitted first.
    plan.preservation_spill_slots = @max(plan.preservation_spill_slots, fork_preservation_slots);
    var fork_values = fork_preservation_values.keyIterator();
    while (fork_values.next()) |name| try plan.preservation_values.put(name.*, {});
    plan.block_indexes = graph.block_indexes;
    graph.block_indexes = .empty;
    if (saved) |input| {
        std.debug.assert(input.sets == null);
        input.sets = cfg_liveness;
        cfg_liveness.blocks = .empty;
    }
    return plan;
}

pub fn isExactEiScalarFamily(function: ir.Function) bool {
    if (function.blocks.items.len == 0 or
        (!function.ret_ty.eql(.half) and !function.ret_ty.eql(.float) and !function.ret_ty.eql(.double))) return false;
    if (function.params.items.len != 2 or function.params.items[0].ty != .ptr or
        !function.params.items[1].ty.eql(.{ .int = 64 })) return false;
    const pointer_attrs = function.params.items[0].attrs orelse return false;
    if (!hasAttrToken(pointer_attrs, "readonly")) return false;
    const entry_switch = switch (function.blocks.items[0].terminator orelse return false) {
        .@"switch" => |switch_term| switch_term,
        else => return false,
    };
    if (!entry_switch.cond_ty.eql(.{ .int = 16 }) or entry_switch.cases.items.len != 5) return false;
    var seen: [5]bool = .{ false, false, false, false, false };
    for (entry_switch.cases.items) |case| {
        if (!case.value_ty.eql(.{ .int = 16 }) or case.value != .int or case.value.int < 0 or case.value.int > 4) return false;
        const index: usize = @intCast(case.value.int);
        if (seen[index]) return false;
        seen[index] = true;
    }
    var switch_count: usize = 0;
    for (function.blocks.items) |block| switch (block.terminator orelse return false) {
        .@"switch" => switch_count += 1,
        .indirectbr => return false,
        .ret, .br, .condbr, .@"unreachable" => {},
    };
    return switch_count == 1;
}

fn hasAttrToken(attrs: []const u8, expected: []const u8) bool {
    var tokens = std.mem.tokenizeAny(u8, attrs, " \t");
    while (tokens.next()) |token| if (std.mem.eql(u8, token, expected)) return true;
    return false;
}

fn isSimpleScalarSelfLoopPhi(block: ir.BasicBlock, phi: ir.PhiInst) bool {
    if (phi.incoming.items.len != 2) return false;
    const metadata = selectorValueMetadata(phi.ty) orelse return false;
    if (metadata.class != .gpr32 and metadata.class != .gpr64) return false;
    const condbr = switch (block.terminator orelse return false) {
        .condbr => |condbr| condbr,
        else => return false,
    };
    const then_self = std.mem.eql(u8, condbr.then_target, block.name);
    const else_self = std.mem.eql(u8, condbr.else_target, block.name);
    if (then_self == else_self) return false;
    var self_incoming: usize = 0;
    for (phi.incoming.items) |incoming| {
        if (std.mem.eql(u8, incoming.block, block.name)) self_incoming += 1;
    }
    return self_incoming == 1;
}

fn callRequiresPreservationFrame(call: ir.CallInst) bool {
    if (call.isDebugVariableLocation()) return false;
    if (!std.mem.startsWith(u8, call.callee, "llvm.")) return true;
    return std.mem.eql(u8, call.callee, "llvm.memset.p0.i64") or
        std.mem.eql(u8, call.callee, "llvm.memset.inline.p0.i64") or
        std.mem.eql(u8, call.callee, "llvm.memcpy.p0.p0.i64") or
        std.mem.eql(u8, call.callee, "llvm.memcpy.inline.p0.p0.i64") or
        std.mem.eql(u8, call.callee, "llvm.abs.i32") or
        std.mem.eql(u8, call.callee, "llvm.abs.i64") or
        std.mem.eql(u8, call.callee, "llvm.abs.i128") or
        std.mem.eql(u8, call.callee, "llvm.ctpop.i64") or
        std.mem.eql(u8, call.callee, "llvm.ctlz.i16") or
        std.mem.eql(u8, call.callee, "llvm.fshl.i32") or
        std.mem.eql(u8, call.callee, "llvm.bitreverse.i32") or
        std.mem.eql(u8, call.callee, "llvm.bitreverse.i64") or
        std.mem.eql(u8, call.callee, "llvm.bswap.i16") or
        std.mem.eql(u8, call.callee, "llvm.bswap.i32") or
        std.mem.eql(u8, call.callee, "llvm.bswap.i64");
}

fn arrayStrideRequiresPreservationFrame(gep: ir.GepInst) bool {
    return gep.source_ty == .aggregate and
        std.mem.startsWith(u8, std.mem.trim(u8, gep.source_ty.aggregate, " \t"), "[") and
        gep.indices.items.len == 1 and
        gep.indices.items[0].ty.eql(.{ .int = 64 }) and
        gep.indices.items[0].value == .named;
}

const PreservationDemand = enum { across_action, call_arguments, fixed_scalar, store };

/// Sites are recorded in instruction order. Each interval contributes its slot
/// width to one contiguous range of sites, and membership needs only one insert.
/// This keeps the original per-site maximum without scanning every interval at
/// every site. Register assignments and interval endpoints are unchanged.
fn recordPreservationDemands(
    plan: *SelectorAllocationPlan,
    intervals: []const SelectorValueInterval,
    positions: []const usize,
    comptime demand: PreservationDemand,
) !void {
    if (positions.len == 0 or intervals.len == 0) return;
    const Change = struct { begin: usize = 0, end: usize = 0 };
    const changes = try plan.allocator.alloc(Change, positions.len + 1);
    defer plan.allocator.free(changes);
    @memset(changes, .{});

    for (intervals) |interval| {
        if (demand == .store and (interval.start == 0 or
            (interval.class != .gpr32 and interval.class != .gpr64))) continue;
        const begin = positionBound(positions, interval.start, true);
        // Argument placement can overwrite a final-use home before a later
        // argument consumes it. Calls include the interval end; other sites
        // require the value to survive the action.
        const end = positionBound(positions, interval.end, demand == .call_arguments);
        if (begin >= end) continue;
        const slots = selectorSpillSlotCount(interval);
        changes[begin].begin += slots;
        changes[end].end += slots;
        if (demand != .fixed_scalar) try plan.preservation_values.put(interval.name, {});
    }
    var live_slots: usize = 0;
    for (changes[0..positions.len]) |change| {
        live_slots -= change.end;
        live_slots += change.begin;
        plan.preservation_spill_slots = @max(plan.preservation_spill_slots, live_slots);
    }
}

/// First site >= position, or > position when equal sites must be excluded.
fn positionBound(positions: []const usize, position: usize, comptime after_equal: bool) usize {
    var low: usize = 0;
    var high = positions.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (positions[middle] < position or (after_equal and positions[middle] == position)) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low;
}

pub fn selectorValueMetadata(ty: ir.Type) ?VirtualRegMetadata {
    if (ty == .ptr) return .{ .class = .gpr64, .bits = 64 };
    if (@import("inspection.zig").isByteVector128(ty)) return .{ .class = .vector_xmm, .bits = 128 };
    return switch (ty) {
        .half => .{ .class = .fp16, .bits = 16 },
        .float => .{ .class = .fp32, .bits = 32 },
        .double => .{ .class = .fp64, .bits = 64 },
        .vector => |vector| if ((vector.len == 2 and (vector.elem_ty == .float or vector.elem_ty == .double or
            (vector.elem_ty == .int and (vector.elem_ty.int == 1 or vector.elem_ty.int == 32 or vector.elem_ty.int == 64)))) or
            (vector.len == 4 and (vector.elem_ty == .float or
                (vector.elem_ty == .int and (vector.elem_ty.int == 1 or vector.elem_ty.int == 32)))))
            .{ .class = .vector_xmm, .bits = 128 }
        else
            null,
        else => selectorIntegerMetadata(ty),
    };
}

fn selectorIntegerMetadata(ty: ir.Type) ?VirtualRegMetadata {
    const bits = intBits(ty) orelse return null;
    return switch (bits) {
        1...32 => .{ .class = .gpr32, .bits = 32 },
        33...64 => .{ .class = .gpr64, .bits = 64 },
        65...128 => .{ .class = .gpr128, .bits = 128 },
        else => null,
    };
}

fn intBits(ty: ir.Type) ?u16 {
    return switch (ty) {
        .int => |bits| bits,
        .void, .half, .float, .double, .x86_fp80, .fp128, .metadata, .ptr, .aggregate, .vector => null,
    };
}

fn selectorInstructionResultMetadata(instruction: ir.Instruction) ?VirtualRegMetadata {
    return switch (instruction.kind) {
        .binary => |binary| selectorValueMetadata(binary.ty),
        .cast => |cast| selectorValueMetadata(cast.to_ty),
        .freeze => |freeze| selectorValueMetadata(freeze.ty),
        .icmp => |icmp| if (icmp.operand_ty == .vector)
            selectorValueMetadata(.{ .vector = .{ .len = icmp.operand_ty.vector.len, .elem_ty = .{ .int = 1 } } })
        else
            .{ .class = .gpr32, .bits = 32 },
        .fcmp => |fcmp| if (fcmp.operand_ty == .vector)
            selectorValueMetadata(.{ .vector = .{ .len = fcmp.operand_ty.vector.len, .elem_ty = .{ .int = 1 } } })
        else
            .{ .class = .gpr32, .bits = 32 },
        .load => |load| selectorValueMetadata(load.ty),
        .call => |call| if (call.ret_ty == .void) null else selectorValueMetadata(call.ret_ty),
        .select => |select| selectorValueMetadata(select.ty),
        .phi => |phi| selectorValueMetadata(phi.ty),
        .extractvalue => |extract| selectorValueMetadata(extract.result_ty),
        .gep => .{ .class = .stack_pointer, .bits = 64 },
        .alloca => |a| if (a.count == null) .{ .class = .stack_object, .bits = 0 } else selectorValueMetadata(.ptr),
        .atomicrmw => |rmw| selectorValueMetadata(rmw.ty),
        .store,
        .cmpxchg,
        .insertvalue,
        .fence,
        => null,
        .extractelement => |extract| if (extract.vector_ty == .vector) selectorValueMetadata(extract.vector_ty.vector.elem_ty.toType()) else null,
        .insertelement => |insert| selectorValueMetadata(insert.vector_ty),
        .shufflevector => |shuffle| selectorValueMetadata(shuffle.lhs_ty),
    };
}

fn recordSelectorIntervalDef(
    allocator: std.mem.Allocator,
    intervals: *std.ArrayList(SelectorValueInterval),
    interval_indexes: *std.StringHashMap(usize),
    name: []const u8,
    metadata: VirtualRegMetadata,
    position: usize,
) !void {
    if (interval_indexes.get(name)) |index| {
        intervals.items[index].start = @min(intervals.items[index].start, position);
        intervals.items[index].end = @max(intervals.items[index].end, position);
        return;
    }
    const index = intervals.items.len;
    try intervals.append(allocator, .{
        .name = name,
        .class = metadata.class,
        .bits = metadata.bits,
        .start = position,
        .end = position,
        .earliest_use = null,
    });
    try interval_indexes.put(name, index);
}

fn recordSelectorIntervalUses(
    intervals: []SelectorValueInterval,
    interval_indexes: std.StringHashMap(usize),
    uses: NameSet,
    position: usize,
) !void {
    var it = uses.iterator();
    while (it.next()) |entry| {
        const index = interval_indexes.get(entry.key_ptr.*) orelse return error.UnsupportedCodegenValue;
        if (intervals[index].earliest_use) |earliest| {
            intervals[index].earliest_use = @min(earliest, position);
        } else {
            intervals[index].earliest_use = position;
        }
        intervals[index].end = @max(intervals[index].end, position);
    }
}

pub fn allocateSelectorIntervals(allocator: std.mem.Allocator, intervals: []const SelectorValueInterval) !SelectorAllocationPlan {
    var ordered: std.ArrayList(SelectorValueInterval) = .empty;
    defer ordered.deinit(allocator);
    try ordered.appendSlice(allocator, intervals);
    std.mem.sort(SelectorValueInterval, ordered.items, {}, selectorIntervalLessThan);

    var plan = SelectorAllocationPlan.init(allocator);
    errdefer plan.deinit();

    var active: std.ArrayList(ActiveAllocation) = .empty;
    defer active.deinit(allocator);

    var occupied = SelectorRegisterOccupancy{};
    for (ordered.items) |interval| {
        expireSelectorIntervals(&active, &occupied, interval.start);
        const assignment = allocateSelectorInterval(&occupied, interval, plan.spill_slots);
        if (std.meta.activeTag(assignment) == .spill) plan.spill_slots += selectorSpillSlotCount(interval);
        try plan.assignments.put(interval.name, assignment);
        try plan.interval_ends.put(interval.name, interval.end);
        if (assignmentUsesRegisters(assignment)) {
            try active.append(allocator, .{ .end = interval.end, .assignment = assignment });
            if (active.items.len > plan.max_active_values) plan.max_active_values = active.items.len;
        }
    }
    return plan;
}

fn selectorSpillSlotCount(interval: SelectorValueInterval) usize {
    return if (interval.bits > 64) 2 else 1;
}

fn selectorIntervalLessThan(_: void, lhs: SelectorValueInterval, rhs: SelectorValueInterval) bool {
    if (lhs.start != rhs.start) return lhs.start < rhs.start;
    return std.mem.lessThan(u8, lhs.name, rhs.name);
}

const SelectorRegisterOccupancy = struct {
    gpr: [6]bool = @splat(false),
    xmm: [8]bool = @splat(false),
};

fn expireSelectorIntervals(active: *std.ArrayList(ActiveAllocation), occupied: *SelectorRegisterOccupancy, position: usize) void {
    var index: usize = 0;
    while (index < active.items.len) {
        if (active.items[index].end < position) {
            releaseSelectorAssignment(occupied, active.items[index].assignment);
            _ = active.swapRemove(index);
            continue;
        }
        index += 1;
    }
}

fn allocateSelectorInterval(occupied: *SelectorRegisterOccupancy, interval: SelectorValueInterval, next_spill_slot: usize) PlannedValueAssignment {
    return switch (interval.class) {
        .gpr32 => if (allocateSelectorReg(occupied)) |reg| .{ .gpr32 = reg } else .{ .spill = next_spill_slot },
        .gpr64 => if (allocateSelectorReg(occupied)) |reg| .{ .gpr64 = reg } else .{ .spill = next_spill_slot },
        .gpr128 => if (allocateSelectorPair(occupied)) |pair| .{ .gpr128 = pair } else .{ .spill = next_spill_slot },
        .fp16 => if (allocateSelectorXmm(occupied)) |reg| .{ .fp16 = reg } else .{ .spill = next_spill_slot },
        .fp32 => if (allocateSelectorXmm(occupied)) |reg| .{ .fp32 = reg } else .{ .spill = next_spill_slot },
        .fp64 => if (allocateSelectorXmm(occupied)) |reg| .{ .fp64 = reg } else .{ .spill = next_spill_slot },
        .vector_xmm => if (allocateSelectorXmm(occupied)) |reg| .{ .vector_xmm = reg } else .{ .spill = next_spill_slot },
        .aggregate_sse => unreachable,
        .stack_object => .stack_object,
        .stack_pointer => if (allocateSelectorReg(occupied)) |reg| .{ .stack_pointer = reg } else .{ .spill = next_spill_slot },
    };
}

fn allocateSelectorReg(occupied: *SelectorRegisterOccupancy) ?ArgReg {
    for (selector_allocatable_regs) |reg| {
        const index = argRegIndex(reg);
        if (!occupied.gpr[index]) {
            occupied.gpr[index] = true;
            return reg;
        }
    }
    return null;
}

fn allocateSelectorPair(occupied: *SelectorRegisterOccupancy) ?RegPair {
    for (selector_allocatable_pairs) |pair| {
        const lo = argRegIndex(pair.lo);
        const hi = argRegIndex(pair.hi);
        if (!occupied.gpr[lo] and !occupied.gpr[hi]) {
            occupied.gpr[lo] = true;
            occupied.gpr[hi] = true;
            return pair;
        }
    }
    return null;
}

fn allocateSelectorXmm(occupied: *SelectorRegisterOccupancy) ?XmmReg {
    for (selector_allocatable_xmm_regs) |reg| {
        const index = xmmRegIndex(reg);
        if (!occupied.xmm[index]) {
            occupied.xmm[index] = true;
            return reg;
        }
    }
    return null;
}

fn releaseSelectorAssignment(occupied: *SelectorRegisterOccupancy, assignment: PlannedValueAssignment) void {
    switch (assignment) {
        .gpr32, .gpr64, .stack_pointer => |reg| occupied.gpr[argRegIndex(reg)] = false,
        .gpr128 => |pair| {
            occupied.gpr[argRegIndex(pair.lo)] = false;
            occupied.gpr[argRegIndex(pair.hi)] = false;
        },
        .fp16, .fp32, .fp64, .vector_xmm => |reg| occupied.xmm[xmmRegIndex(reg)] = false,
        .stack_object, .spill => {},
    }
}

fn assignmentUsesRegisters(assignment: PlannedValueAssignment) bool {
    return switch (assignment) {
        .gpr32, .gpr64, .gpr128, .fp16, .fp32, .fp64, .vector_xmm, .stack_pointer => true,
        .stack_object, .spill => false,
    };
}

fn collectPressureExemptValues(exempt_values: *NameSet, function: ir.Function) !void {
    var changed = true;
    while (changed) {
        changed = false;
        for (function.blocks.items) |block| {
            for (block.instructions.items) |instruction| {
                if (instruction.removed) continue;
                const result = instruction.result orelse continue;
                switch (instruction.kind) {
                    .cmpxchg => {
                        if (!exempt_values.contains(result)) {
                            try exemptValuesPut(exempt_values, result);
                            changed = true;
                        }
                    },
                    .alloca => |a| {
                        if (a.count == null and !exempt_values.contains(result)) {
                            try exemptValuesPut(exempt_values, result);
                            changed = true;
                        }
                    },
                    .insertvalue => |insert| {
                        if (sysv_abi.sseAggregateReturnKind(insert.aggregate_ty) != null and !exempt_values.contains(result)) {
                            try exemptValuesPut(exempt_values, result);
                            changed = true;
                        }
                    },
                    .gep => |gep| {
                        // A byte GEP may materialize its stack-derived address in a
                        // register. Its uses, including PHI edges, need an interval.
                        if (@import("composed_helpers.zig").isBytePointerSource(gep.source_ty)) continue;
                        const ptr_name = namedValue(gep.ptr) orelse continue;
                        if (exempt_values.contains(ptr_name) and !exempt_values.contains(result)) {
                            try exemptValuesPut(exempt_values, result);
                            changed = true;
                        }
                    },
                    .call => |call| {
                        const is_overflow_tuple = std.mem.eql(u8, call.callee, "llvm.uadd.with.overflow.i32") or
                            std.mem.eql(u8, call.callee, "llvm.usub.with.overflow.i32") or
                            std.mem.eql(u8, call.callee, "llvm.uadd.with.overflow.i64") or
                            std.mem.eql(u8, call.callee, "llvm.usub.with.overflow.i64") or
                            std.mem.eql(u8, call.callee, "llvm.smul.with.overflow.i64") or
                            std.mem.eql(u8, call.callee, "llvm.umul.with.overflow.i64") or
                            std.mem.eql(u8, call.callee, "llvm.smul.with.overflow.i128");
                        if ((is_overflow_tuple or sysv_abi.hasTwoLaneReturn(call.ret_ty)) and !exempt_values.contains(result)) {
                            try exemptValuesPut(exempt_values, result);
                            changed = true;
                        }
                    },
                    else => {},
                }
            }
        }
    }
}

fn collectAggregateReturnLeafUses(
    uses: *NameSet,
    function: ir.Function,
    terminator: ir.Terminator,
    pressure_exempt_values: NameSet,
) !void {
    const ret = switch (terminator) {
        .ret => |ret| ret,
        else => return,
    };
    if (sysv_abi.sseAggregateReturnKind(ret.ty) == null) return;
    var aggregate = ret.value orelse return;
    var depth: usize = 0;
    while (depth < 2) : (depth += 1) {
        const name = namedValue(aggregate) orelse return;
        const instruction = findInstruction(function, name) orelse return;
        const insert = switch (instruction.kind) {
            .insertvalue => |insert| insert,
            else => return,
        };
        try addNamedPressureUse(uses, insert.value, pressure_exempt_values);
        aggregate = insert.aggregate;
    }
}

fn findInstruction(function: ir.Function, name: []const u8) ?ir.Instruction {
    for (function.blocks.items) |block| {
        for (block.instructions.items) |instruction| {
            if (instruction.result) |result| if (std.mem.eql(u8, result, name)) return instruction;
        }
    }
    return null;
}

fn exemptValuesPut(exempt_values: *NameSet, name: []const u8) !void {
    try exempt_values.put(name, {});
}

fn collectBlockUsesAndDefs(stage_block: *StageTwoBlock, block: ir.BasicBlock, pressure_exempt_values: NameSet) !void {
    for (block.instructions.items) |instruction| {
        if (instruction.removed) continue;
        if (instruction.kind != .phi) try collectInstructionUses(stage_block, instruction, pressure_exempt_values);
        if (instruction.result) |result| try stage_block.defs.put(result, {});
    }
    if (block.terminator) |terminator| try collectTerminatorUses(stage_block, terminator, pressure_exempt_values);
}

fn collectInstructionUses(stage_block: *StageTwoBlock, instruction: ir.Instruction, pressure_exempt_values: NameSet) !void {
    switch (instruction.kind) {
        .binary => |binary| {
            try addBlockUse(stage_block, binary.lhs, pressure_exempt_values);
            try addBlockUse(stage_block, binary.rhs, pressure_exempt_values);
        },
        .cast => |cast| try addBlockUse(stage_block, cast.value, pressure_exempt_values),
        .freeze => |freeze| try addBlockUse(stage_block, freeze.value, pressure_exempt_values),
        .icmp => |icmp| {
            try addBlockUse(stage_block, icmp.lhs, pressure_exempt_values);
            try addBlockUse(stage_block, icmp.rhs, pressure_exempt_values);
        },
        .fcmp => |fcmp| {
            try addBlockUse(stage_block, fcmp.lhs, pressure_exempt_values);
            try addBlockUse(stage_block, fcmp.rhs, pressure_exempt_values);
        },
        .select => |select| {
            try addBlockUse(stage_block, select.cond, pressure_exempt_values);
            try addBlockUse(stage_block, select.true_value, pressure_exempt_values);
            try addBlockUse(stage_block, select.false_value, pressure_exempt_values);
        },
        .phi => {},
        .alloca => |a| if (a.count) |count| try addBlockUse(stage_block, count.value, pressure_exempt_values),
        .fence => {},
        .load => |load| try addBlockUse(stage_block, load.ptr, pressure_exempt_values),
        .store => |store| {
            try addBlockUse(stage_block, store.value, pressure_exempt_values);
            try addBlockUse(stage_block, store.ptr, pressure_exempt_values);
        },
        .atomicrmw => |atomicrmw| {
            try addBlockUse(stage_block, atomicrmw.ptr, pressure_exempt_values);
            try addBlockUse(stage_block, atomicrmw.value, pressure_exempt_values);
        },
        .cmpxchg => |cmpxchg| {
            try addBlockUse(stage_block, cmpxchg.ptr, pressure_exempt_values);
            try addBlockUse(stage_block, cmpxchg.expected, pressure_exempt_values);
            try addBlockUse(stage_block, cmpxchg.replacement, pressure_exempt_values);
        },
        .extractelement => |extract| {
            try addBlockUse(stage_block, extract.vector, pressure_exempt_values);
            try addBlockUse(stage_block, extract.index, pressure_exempt_values);
        },
        .insertelement => |insert| {
            try addBlockUse(stage_block, insert.vector, pressure_exempt_values);
            try addBlockUse(stage_block, insert.value, pressure_exempt_values);
            try addBlockUse(stage_block, insert.index, pressure_exempt_values);
        },
        .shufflevector => |shuffle| {
            try addBlockUse(stage_block, shuffle.lhs, pressure_exempt_values);
            try addBlockUse(stage_block, shuffle.rhs, pressure_exempt_values);
            try addBlockUse(stage_block, shuffle.mask, pressure_exempt_values);
        },
        .extractvalue => |extract| try addBlockUse(stage_block, extract.aggregate, pressure_exempt_values),
        .insertvalue => |insert| {
            try addBlockUse(stage_block, insert.aggregate, pressure_exempt_values);
            try addBlockUse(stage_block, insert.value, pressure_exempt_values);
        },
        .gep => |gep| {
            try addBlockUse(stage_block, gep.ptr, pressure_exempt_values);
            for (gep.indices.items) |index| try addBlockUse(stage_block, index.value, pressure_exempt_values);
        },
        .call => |call| {
            if (call.isDebugVariableLocation()) return;
            if (call.callee_value) |callee| try addBlockUse(stage_block, callee, pressure_exempt_values);
            for (call.args.items) |arg| try addBlockUse(stage_block, arg.value, pressure_exempt_values);
        },
    }
}

fn collectTerminatorUses(stage_block: *StageTwoBlock, terminator: ir.Terminator, pressure_exempt_values: NameSet) !void {
    switch (terminator) {
        .ret => |ret| if (ret.value) |value| try addBlockUse(stage_block, value, pressure_exempt_values),
        .br => {},
        .condbr => |condbr| try addBlockUse(stage_block, condbr.cond, pressure_exempt_values),
        .@"switch" => |switch_term| {
            try addBlockUse(stage_block, switch_term.cond, pressure_exempt_values);
            for (switch_term.cases.items) |case| try addBlockUse(stage_block, case.value, pressure_exempt_values);
        },
        .indirectbr => |indirectbr| try addBlockUse(stage_block, indirectbr.addr, pressure_exempt_values),
        .@"unreachable" => {},
    }
}

pub fn collectInstructionNamedUses(uses: anytype, instruction: ir.Instruction, pressure_exempt_values: NameSet) !void {
    switch (instruction.kind) {
        .binary => |binary| {
            try addNamedPressureUse(uses, binary.lhs, pressure_exempt_values);
            try addNamedPressureUse(uses, binary.rhs, pressure_exempt_values);
        },
        .cast => |cast| try addNamedPressureUse(uses, cast.value, pressure_exempt_values),
        .freeze => |freeze| try addNamedPressureUse(uses, freeze.value, pressure_exempt_values),
        .icmp => |icmp| {
            try addNamedPressureUse(uses, icmp.lhs, pressure_exempt_values);
            try addNamedPressureUse(uses, icmp.rhs, pressure_exempt_values);
        },
        .fcmp => |fcmp| {
            try addNamedPressureUse(uses, fcmp.lhs, pressure_exempt_values);
            try addNamedPressureUse(uses, fcmp.rhs, pressure_exempt_values);
        },
        .select => |select| {
            try addNamedPressureUse(uses, select.cond, pressure_exempt_values);
            try addNamedPressureUse(uses, select.true_value, pressure_exempt_values);
            try addNamedPressureUse(uses, select.false_value, pressure_exempt_values);
        },
        .phi => {},
        .alloca => |a| if (a.count) |count| try addNamedPressureUse(uses, count.value, pressure_exempt_values),
        .fence => {},
        .load => |load| try addNamedPressureUse(uses, load.ptr, pressure_exempt_values),
        .store => |store| {
            try addNamedPressureUse(uses, store.value, pressure_exempt_values);
            try addNamedPressureUse(uses, store.ptr, pressure_exempt_values);
        },
        .atomicrmw => |atomicrmw| {
            try addNamedPressureUse(uses, atomicrmw.ptr, pressure_exempt_values);
            try addNamedPressureUse(uses, atomicrmw.value, pressure_exempt_values);
        },
        .cmpxchg => |cmpxchg| {
            try addNamedPressureUse(uses, cmpxchg.ptr, pressure_exempt_values);
            try addNamedPressureUse(uses, cmpxchg.expected, pressure_exempt_values);
            try addNamedPressureUse(uses, cmpxchg.replacement, pressure_exempt_values);
        },
        .extractelement => |extract| {
            try addNamedPressureUse(uses, extract.vector, pressure_exempt_values);
            try addNamedPressureUse(uses, extract.index, pressure_exempt_values);
        },
        .insertelement => |insert| {
            try addNamedPressureUse(uses, insert.vector, pressure_exempt_values);
            try addNamedPressureUse(uses, insert.value, pressure_exempt_values);
            try addNamedPressureUse(uses, insert.index, pressure_exempt_values);
        },
        .shufflevector => |shuffle| {
            try addNamedPressureUse(uses, shuffle.lhs, pressure_exempt_values);
            try addNamedPressureUse(uses, shuffle.rhs, pressure_exempt_values);
            try addNamedPressureUse(uses, shuffle.mask, pressure_exempt_values);
        },
        .extractvalue => |extract| try addNamedPressureUse(uses, extract.aggregate, pressure_exempt_values),
        .insertvalue => |insert| {
            try addNamedPressureUse(uses, insert.aggregate, pressure_exempt_values);
            try addNamedPressureUse(uses, insert.value, pressure_exempt_values);
        },
        .gep => |gep| {
            try addNamedPressureUse(uses, gep.ptr, pressure_exempt_values);
            for (gep.indices.items) |index| try addNamedPressureUse(uses, index.value, pressure_exempt_values);
        },
        .call => |call| {
            if (call.isDebugVariableLocation()) return;
            if (call.callee_value) |callee| try addNamedPressureUse(uses, callee, pressure_exempt_values);
            for (call.args.items) |arg| try addNamedPressureUse(uses, arg.value, pressure_exempt_values);
        },
    }
}

pub fn instructionUsesName(allocator: std.mem.Allocator, instruction: ir.Instruction, name: []const u8) !bool {
    var uses = NameSet.init(allocator);
    defer uses.deinit();
    var exemptions = NameSet.init(allocator);
    defer exemptions.deinit();
    try collectInstructionNamedUses(&uses, instruction, exemptions);
    return uses.contains(name);
}

pub fn collectTerminatorNamedUses(uses: anytype, terminator: ir.Terminator, pressure_exempt_values: NameSet) !void {
    switch (terminator) {
        .ret => |ret| if (ret.value) |value| try addNamedPressureUse(uses, value, pressure_exempt_values),
        .br => {},
        .condbr => |condbr| try addNamedPressureUse(uses, condbr.cond, pressure_exempt_values),
        .@"switch" => |switch_term| {
            try addNamedPressureUse(uses, switch_term.cond, pressure_exempt_values);
            for (switch_term.cases.items) |case| try addNamedPressureUse(uses, case.value, pressure_exempt_values);
        },
        .indirectbr => |indirectbr| try addNamedPressureUse(uses, indirectbr.addr, pressure_exempt_values),
        .@"unreachable" => {},
    }
}

pub fn terminatorUsesName(allocator: std.mem.Allocator, terminator: ir.Terminator, name: []const u8) !bool {
    var uses = NameSet.init(allocator);
    defer uses.deinit();
    var exemptions = NameSet.init(allocator);
    defer exemptions.deinit();
    try collectTerminatorNamedUses(&uses, terminator, exemptions);
    return uses.contains(name);
}

fn instructionPressureBoundary(instruction: ir.Instruction) []const u8 {
    return instruction.result orelse @tagName(instruction.kind);
}

fn addNamedPressureUse(set: anytype, value: ir.Value, pressure_exempt_values: NameSet) !void {
    const name = namedValue(value) orelse return;
    if (pressure_exempt_values.contains(name)) return;
    try set.put(name, {});
}

fn addBlockUse(stage_block: *StageTwoBlock, value: ir.Value, pressure_exempt_values: NameSet) !void {
    const name = namedValue(value) orelse return;
    if (pressure_exempt_values.contains(name)) return;
    if (stage_block.defs.contains(name)) return;
    try stage_block.uses.put(name, {});
}

pub fn namedValue(value: ir.Value) ?[]const u8 {
    return switch (value) {
        .named => |name| if (std.mem.startsWith(u8, name, "@") or std.mem.startsWith(u8, name, "!")) null else name,
        .int, .fp, .undef, .poison, .null_value, .zero_initializer, .vector, .constant_expr => null,
    };
}

fn unionSet(dst: *NameSet, src: NameSet) !void {
    var it = src.iterator();
    while (it.next()) |entry| try dst.put(entry.key_ptr.*, {});
}

fn replaceSet(dst: *NameSet, src: NameSet) !bool {
    if (setEquals(dst.*, src)) return false;
    dst.clearRetainingCapacity();
    try unionSet(dst, src);
    return true;
}

fn setEquals(lhs: NameSet, rhs: NameSet) bool {
    if (lhs.count() != rhs.count()) return false;
    var it = lhs.iterator();
    while (it.next()) |entry| {
        if (!rhs.contains(entry.key_ptr.*)) return false;
    }
    return true;
}

const worklist_loop_source =
    \\define i64 @cycle(i64 %value, i1 %choose, i1 %again) {
    \\entry:
    \\ br label %header
    \\header:
    \\ %current = phi i64 [ %value, %entry ], [ %left_value, %left ], [ %right_value, %right ]
    \\ br i1 %choose, label %left, label %right
    \\left:
    \\ %left_value = add i64 %current, 1
    \\ br i1 %again, label %header, label %exit
    \\right:
    \\ %right_value = sub i64 %current, 1
    \\ br i1 %again, label %header, label %exit
    \\exit:
    \\ %result = phi i64 [ %left_value, %left ], [ %right_value, %right ]
    \\ ret i64 %result
    \\dead:
    \\ ret i64 %value
    \\}
;

test "stage two worklist retains uses through every indirect successor" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\define i64 @indirect(ptr %address, i64 %a, i64 %b) {
        \\entry:
        \\ indirectbr ptr %address, [label %left, label %right]
        \\left:
        \\ %x = add i64 %a, 1
        \\ ret i64 %x
        \\right:
        \\ %y = add i64 %b, 2
        \\ ret i64 %y
        \\}
    );
    defer module.deinit();
    try module.verify();
    var live = try buildStageTwoLiveness(std.testing.allocator, module.functions.items[0]);
    defer live.deinit();
    try std.testing.expectEqual(@as(usize, 2), live.edge_count);
    try std.testing.expectEqual(@as(usize, 2), live.blocks.items[0].live_out.count());
    try std.testing.expect(live.blocks.items[0].live_out.contains("a"));
    try std.testing.expect(live.blocks.items[0].live_out.contains("b"));
    try std.testing.expectEqual(@as(usize, 0), live.blocks.items[0].live_in_count);
    try expectLivenessMatchesFullSweeps(std.testing.allocator, module.functions.items[0], live);
}

test "stage two worklist derived IN preserves seed and first outgoing backing across solves" {
    const a = std.testing.allocator;
    // Equal raw names have distinct, stable addresses in the two versions.
    const storage = try a.dupe(u8, "xxxyyxxxyy");
    defer a.free(storage);
    var module = try ir.Module.parse(a,
        \\define i64 @keys(i64 %x, i64 %y, i1 %take) {
        \\entry:
        \\ br label %before
        \\before:
        \\ br label %middle
        \\middle:
        \\ %local = add i64 %x, 1
        \\ br i1 %take, label %left, label %right
        \\left:
        \\ %ll = add i64 %x, %y
        \\ br label %join
        \\right:
        \\ %rr = sub i64 %x, %y
        \\ br label %join
        \\join:
        \\ %p = phi i64 [ %ll, %left ], [ %rr, %right ]
        \\ ret i64 %p
        \\}
    );
    defer module.deinit();
    try module.verify();
    const function = module.functions.items[0];
    for ([_]usize{ 0, 5 }) |offset| {
        const names: []u8 = storage[offset..][0..5];
        function.blocks.items[2].instructions.items[0].kind.binary.lhs = .{ .named = names[0..1] };
        function.blocks.items[3].instructions.items[0].kind.binary.lhs = .{ .named = names[1..2] };
        function.blocks.items[4].instructions.items[0].kind.binary.lhs = .{ .named = names[2..3] };
        function.blocks.items[3].instructions.items[0].kind.binary.rhs = .{ .named = names[3..4] };
        function.blocks.items[4].instructions.items[0].kind.binary.rhs = .{ .named = names[4..5] };
        var live = try buildStageTwoLiveness(a, function);
        defer live.deinit();
        try expectLivenessMatchesFullSweeps(a, function, live);
        const middle = &live.blocks.items[2];
        const out_x = middle.live_out.getKey("x").?;
        const out_y = middle.live_out.getKey("y").?;
        try std.testing.expect(out_x.ptr == names.ptr + 1 or out_x.ptr == names.ptr + 2);
        try std.testing.expect(out_y.ptr == names.ptr + 3 or out_y.ptr == names.ptr + 4);
        var keys = IncomingKeys.init(middle);
        while (keys.next()) |key| {
            if (std.mem.eql(u8, key, "x")) try std.testing.expect(key.ptr == names.ptr);
            if (std.mem.eql(u8, key, "y")) try std.testing.expect(key.ptr == out_y.ptr);
        }
        try std.testing.expect(live.blocks.items[1].live_out.getKey("x").?.ptr == names.ptr);
        try std.testing.expect(live.blocks.items[1].live_out.getKey("y").?.ptr == out_y.ptr);
        try std.testing.expect(live.blocks.items[3].live_out.contains("ll"));
        try std.testing.expect(!containsIncoming(&live.blocks.items[3], "ll"));
    }
}

test "stage two worklist derived IN keeps the seed backing when a local definition kills the outgoing key" {
    const a = std.testing.allocator;
    const seed = try a.dupe(u8, "a");
    defer a.free(seed);
    const outgoing = try a.dupe(u8, "a");
    defer a.free(outgoing);
    var block = StageTwoBlock.init(a, "block");
    defer block.deinit();
    try block.seed_in.put(seed, {});
    try block.defs.put(outgoing, {});
    try block.live_out.put(outgoing, {});
    var keys = IncomingKeys.init(&block);
    try std.testing.expect(containsIncoming(&block, outgoing));
    try std.testing.expect(keys.next().?.ptr == seed.ptr);
    try std.testing.expect(keys.next() == null);
}

test "stage two worklist matches independent full sweeps across loop edges and unreachable blocks" {
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, worklist_loop_source);
    defer module.deinit();
    try module.verify();
    const function = module.functions.items[0];
    var live = try buildStageTwoLiveness(a, function);
    defer live.deinit();
    try expectLivenessMatchesFullSweeps(a, function, live);
    try std.testing.expect(containsIncoming(&live.blocks.items[5], "value"));
}

fn expectLivenessMatchesFullSweeps(a: std.mem.Allocator, function: ir.Function, live: StageTwoLiveness) !void {
    var graph = try planningGraph(a, function);
    defer graph.deinit();
    const State = struct { incoming: NameSet, outgoing: NameSet };
    const expected = try a.alloc(State, function.blocks.items.len);
    defer a.free(expected);
    for (expected) |*state| state.* = .{ .incoming = NameSet.init(a), .outgoing = NameSet.init(a) };
    defer for (expected) |*state| {
        state.incoming.deinit();
        state.outgoing.deinit();
    };
    var next_out = NameSet.init(a);
    defer next_out.deinit();
    var next_in = NameSet.init(a);
    defer next_in.deinit();
    var changed = true;
    var sweeps: usize = 0;
    while (changed) {
        changed = false;
        sweeps += 1;
        try std.testing.expect(sweeps < 64);
        // Deliberately use complete forward sweeps instead of the production
        // predecessor worklist. Uses/defs are fixed; propagation is independent.
        for (live.blocks.items, 0..) |block, index| {
            next_out.clearRetainingCapacity();
            try unionSet(&next_out, block.phi_out);
            for (graph.successors(index)) |successor| try unionSet(&next_out, expected[successor].incoming);
            next_in.clearRetainingCapacity();
            try unionSet(&next_in, next_out);
            var defs = block.defs.keyIterator();
            while (defs.next()) |name| _ = next_in.remove(name.*);
            try unionSet(&next_in, block.uses);
            if (try replaceSet(&expected[index].outgoing, next_out)) changed = true;
            if (try replaceSet(&expected[index].incoming, next_in)) changed = true;
        }
    }
    for (live.blocks.items, expected) |*block, state| {
        try std.testing.expectEqual(@as(usize, state.incoming.count()), block.live_in_count);
        var remaining = try state.incoming.clone();
        defer remaining.deinit();
        var keys = IncomingKeys.init(block);
        while (keys.next()) |name| try std.testing.expect(remaining.remove(name));
        try std.testing.expectEqual(@as(u32, 0), remaining.count());
        try std.testing.expect(setEquals(block.live_out, state.outgoing));
    }
}

test "stage two worklist handles more than sixteen unique switch successors" {
    const a = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const writer = &output.writer;
    try writer.writeAll("define i64 @fanout(i32 %index, i64 %live) {\nentry:\n switch i32 %index, label %target0 [\n");
    for (0..20) |index| try writer.print(" i32 {d}, label %target{d}\n", .{ index, index });
    try writer.writeAll(" ]\n");
    for (0..20) |index| try writer.print("target{d}:\n ret i64 %live\n", .{index});
    try writer.writeAll("}\n");
    var module = try ir.Module.parse(a, output.written());
    defer module.deinit();
    try module.verify();
    const summary = try analyzeStageTwoNoSpillEnvelope(a, module.functions.items[0]);
    try std.testing.expectEqual(@as(usize, 21), summary.blocks);
    try std.testing.expectEqual(@as(usize, 20), summary.edges);
    try std.testing.expectEqual(@as(usize, 1), summary.max_live_out);
    try std.testing.expectEqual(@as(usize, 2), summary.max_pressure);
    var live = try buildStageTwoLiveness(a, module.functions.items[0]);
    defer live.deinit();
    try expectLivenessMatchesFullSweeps(a, module.functions.items[0], live);
}

const worklist_self_loop_source =
    \\define i64 @self_loop(i64 %value, i1 %again) {
    \\entry:
    \\ br label %loop
    \\exit:
    \\ ret i64 %next
    \\loop:
    \\ %current = phi i64 [ %value, %entry ], [ %next, %loop ]
    \\ %next = add i64 %current, 1
    \\ br i1 %again, label %loop, label %exit
    \\dead:
    \\ %unused = add i64 %value, 3
    \\ br label %dead
    \\}
;

const worklist_late_growth_source =
    \\define i64 @late_growth(i64 %a, i64 %b, i1 %choose) {
    \\entry:
    \\ br label %fork
    \\exit:
    \\ %sum = add i64 %a, %b
    \\ ret i64 %sum
    \\left:
    \\ br label %tail
    \\right:
    \\ br label %tail
    \\tail:
    \\ br label %exit
    \\fork:
    \\ br i1 %choose, label %left, label %right
    \\}
;

test "stage two worklist matches full sweeps for PHI and unreachable self loops" {
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, worklist_self_loop_source);
    defer module.deinit();
    try module.verify();
    var live = try buildStageTwoLiveness(a, module.functions.items[0]);
    defer live.deinit();
    try expectLivenessMatchesFullSweeps(a, module.functions.items[0], live);
    try std.testing.expect(live.blocks.items[2].live_out.contains("next"));
    try std.testing.expect(!containsIncoming(&live.blocks.items[2], "next"));
    try std.testing.expect(containsIncoming(&live.blocks.items[3], "value"));
    try std.testing.expect(live.blocks.items[3].live_out.contains("value"));
}

test "stage two worklist origin hits preserve first backing and the full table growth path" {
    const a = std.testing.allocator;
    const backing = try a.dupe(u8, "xx");
    defer a.free(backing);
    var failing = std.testing.FailingAllocator.init(a, .{});
    var out = NameSet.init(failing.allocator());
    defer out.deinit();
    var words = [_]u64{ 0, 0 };
    // The first key can be a PHI seed. Two independent origins may have
    // equal spelling with different backing, including across word 64.
    try out.put(backing[0..1], {});
    try std.testing.expect(try OutgoingOrigins.foundOutgoing(&words, 0, backing[1..2], &out));
    try std.testing.expect(try OutgoingOrigins.foundOutgoing(&words, 64, backing[0..1], &out));
    try std.testing.expectEqualSlices(u64, &.{ 1, 1 }, &words);
    try std.testing.expect(out.getKey("x").?.ptr == backing.ptr);

    const fillers = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g" };
    for (fillers) |key| {
        if (out.unmanaged.available == 0) break;
        try out.put(key, {});
    }
    try std.testing.expectEqual(@as(u32, 0), out.unmanaged.available);
    const capacity = out.capacity();
    failing.fail_index = failing.alloc_index;
    try std.testing.expect(try OutgoingOrigins.foundOutgoing(&words, 0, backing[1..2], &out));
    try std.testing.expect(failing.has_induced_failure);
    try std.testing.expectError(error.OutOfMemory, OutgoingOrigins.foundOutgoing(&words, 1, "new", &out));
    try std.testing.expectEqual(@as(u64, 1), words[0]);
    failing.fail_index = std.math.maxInt(usize);
    try std.testing.expect(try OutgoingOrigins.foundOutgoing(&words, 0, backing[1..2], &out));
    try std.testing.expect(out.capacity() > capacity);
    try std.testing.expect(out.getKey("x").?.ptr == backing.ptr);
    try std.testing.expect(!try OutgoingOrigins.foundOutgoing(&words, 1, "new", &out));
    try std.testing.expect(try OutgoingOrigins.foundOutgoing(&words, 1, "new", &out));
}

test "stage two worklist bounds origin storage and releases partial optional allocations" {
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, worklist_late_growth_source);
    defer module.deinit();
    var graph = try planningGraph(a, module.functions.items[0]);
    defer graph.deinit();
    var blocks: [6]StageTwoBlock = undefined;
    for (&blocks) |*block| block.* = StageTwoBlock.init(a, "");
    defer for (&blocks) |*block| block.deinit();
    try blocks[1].seed_in.put("x", {});
    for (0..3) |fail_at| {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = fail_at });
        try std.testing.expect(OutgoingOrigins.init(failing.allocator(), &blocks, graph) == null);
        try std.testing.expect(failing.has_induced_failure);
        try std.testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
    }
    var origins = OutgoingOrigins.init(a, &blocks, graph).?;
    defer origins.deinit(a);
    try std.testing.expect(origins.row(1) == null);
    try std.testing.expectEqualSlices(u64, &.{0}, origins.row(5).?);
    try std.testing.expect(OutgoingOrigins.planeStride(10000, 20000, 3000) == null);
    try std.testing.expect(OutgoingOrigins.planeStride(100, std.math.maxInt(usize), 2) == null);
}

test "stage two worklist compact origin propagation matches full sweeps across a diamond and an unreachable cycle" {
    const a = std.testing.allocator;
    var source: std.Io.Writer.Allocating = .init(a);
    defer source.deinit();
    // Preserve the trailing fork, whose two successors both acquire the
    // same two seeds from the exit after their initial worklist pops.
    const end = std.mem.lastIndexOfScalar(u8, worklist_late_growth_source, '}').?;
    try source.writer.writeAll(worklist_late_growth_source[0..end]);
    try source.writer.writeByte('\n');
    for (0..64) |n| try source.writer.print("extra{d}:\n br label %extra{d}\n", .{ n, (n + 1) % 64 });
    try source.writer.writeAll("}\n");
    var module = try ir.Module.parse(a, source.written());
    defer module.deinit();
    try module.verify();
    for (0..2) |_| {
        var live = try buildStageTwoLiveness(a, module.functions.items[0]);
        defer live.deinit();
        try expectLivenessMatchesFullSweeps(a, module.functions.items[0], live);
        try std.testing.expectEqual(@as(usize, 2), live.blocks.items[5].live_out.count());
    }
}

test "stage two worklist propagates late growth through overlapping successor sets and resets per solve" {
    const a = std.testing.allocator;
    var module = try ir.Module.parse(a, worklist_late_growth_source);
    defer module.deinit();
    try module.verify();
    // In reverse block order the fork and its successors are visited before
    // the exit sends its uses, requiring propagation after their first pops.
    for (0..2) |_| {
        var live = try buildStageTwoLiveness(a, module.functions.items[0]);
        defer live.deinit();
        try expectLivenessMatchesFullSweeps(a, module.functions.items[0], live);
        try std.testing.expectEqual(@as(usize, 2), live.blocks.items[5].live_out.count());
        try std.testing.expect(live.blocks.items[5].live_out.contains("a"));
        try std.testing.expect(live.blocks.items[5].live_out.contains("b"));
        try std.testing.expect(containsIncoming(&live.blocks.items[5], "choose"));
        try std.testing.expectEqual(@as(usize, 0), live.blocks.items[0].live_in_count);
    }
}

fn checkIncrementalWorklistAllocation(allocator: std.mem.Allocator, function: ir.Function) !void {
    var live = try buildStageTwoLiveness(allocator, function);
    defer live.deinit();
    try std.testing.expectEqual(function.blocks.items.len, live.blocks.items.len);
}

test "stage two worklist cleans pending batches on self loop and late growth allocation failures" {
    for ([_][]const u8{ worklist_self_loop_source, worklist_late_growth_source }) |source| {
        var module = try ir.Module.parse(std.testing.allocator, source);
        defer module.deinit();
        var moving = std.testing.FailingAllocator.init(std.testing.allocator, .{ .resize_fail_index = 0 });
        try std.testing.checkAllAllocationFailures(moving.allocator(), checkIncrementalWorklistAllocation, .{module.functions.items[0]});
        try module.verify();
    }
}

test "stage two worklist grows populated pending batches through late requeues and allocation failures" {
    const a = std.testing.allocator;
    var output: std.Io.Writer.Allocating = .init(a);
    defer output.deinit();
    const writer = &output.writer;
    try writer.writeAll("define i64 @batch_growth(i1 %choose");
    for (0..20) |index| try writer.print(", i64 %v{d}", .{index});
    try writer.writeAll(
        \\) {
        \\entry:
        \\ br label %fork
        \\exit:
        \\ %sum0 = add i64 %v0, %v1
        \\
    );
    for (2..20) |index| try writer.print(" %sum{d} = add i64 %sum{d}, %v{d}\n", .{ index - 1, index - 2, index });
    try writer.writeAll(
        \\ ret i64 %sum18
        \\left:
        \\ br label %tail
        \\right:
        \\ br label %tail
        \\tail:
        \\ br label %exit
        \\fork:
        \\ br i1 %choose, label %left, label %right
        \\}
        \\
    );
    var module = try ir.Module.parse(a, output.written());
    defer module.deinit();
    try module.verify();
    const function = module.functions.items[0];
    var live = try buildStageTwoLiveness(a, function);
    defer live.deinit();
    try expectLivenessMatchesFullSweeps(a, function, live);
    try std.testing.expectEqual(@as(usize, 20), live.blocks.items[5].live_out.count());
    try std.testing.expectEqual(@as(usize, 21), live.blocks.items[5].live_in_count);
    // Twenty additions exceed the initial list capacity both during seeding
    // and after the empty tail/branch blocks have already been popped. Forced
    // moving growth exercises failures after sets and batches are populated.
    var moving = std.testing.FailingAllocator.init(a, .{ .resize_fail_index = 0 });
    try std.testing.checkAllAllocationFailures(moving.allocator(), checkIncrementalWorklistAllocation, .{function});
    try module.verify();
}

fn checkWorklistAllocation(allocator: std.mem.Allocator, function: ir.Function) !void {
    const summary = try analyzeStageTwoNoSpillEnvelope(allocator, function);
    try std.testing.expectEqual(@as(usize, 6), summary.blocks);
    try std.testing.expectEqual(@as(usize, 7), summary.edges);
}

test "stage two worklist cleans every partial allocation without mutating source" {
    var module = try ir.Module.parse(std.testing.allocator, worklist_loop_source);
    defer module.deinit();
    // In-place list growth depends on allocator page layout. Force moving
    // growth so each injected index identifies the same allocation every run.
    var moving = std.testing.FailingAllocator.init(std.testing.allocator, .{ .resize_fail_index = 0 });
    try std.testing.checkAllAllocationFailures(moving.allocator(), checkWorklistAllocation, .{module.functions.items[0]});
    try module.verify();
}

fn checkIndexedPlanAllocation(allocator: std.mem.Allocator, function: ir.Function) !void {
    var plan = try buildSelectorAllocationPlan(allocator, function);
    defer plan.deinit();
    try std.testing.expectEqual(@as(usize, 4), plan.block_indexes.count());
    try std.testing.expectEqual(@as(?usize, 1), plan.blockIndex("\"left\""));
    try std.testing.expectEqual(@as(?usize, null), plan.blockIndex("absent"));
}

fn checkFramePlanAllocation(allocator: std.mem.Allocator, function: ir.Function, expected: StageTwoSummary, consume: bool) !void {
    var saved: FrameLiveness = .{};
    defer saved.deinit();
    var plan = buildSelectorAllocationPlanWithFrameLiveness(allocator, function, null, &saved) catch |err| {
        try std.testing.expect(saved.sets == null);
        return err;
    };
    defer plan.deinit();
    try std.testing.expect(saved.sets != null);
    if (!consume) return;
    const result = framePressure(allocator, function, &saved);
    try std.testing.expect(saved.sets == null);
    try std.testing.expectEqualDeep(expected, try result);
    try std.testing.expectEqual(@as(?usize, 1), plan.blockIndex("\"left\""));
}

test "stage two indexed plan owns its transferred graph index through every allocation failure" {
    var module = try ir.Module.parse(std.testing.allocator,
        \\declare i64 @helper(i64)
        \\define i64 @indexed_plan(ptr %output, i64 %input, i1 %choose) {
        \\entry:
        \\ %seed = add i64 %input, 1
        \\ store i64 %seed, ptr %output
        \\ br i1 %choose, label %left, label %right
        \\left:
        \\ %x = call i64 @helper(i64 %seed)
        \\ br label %join
        \\right:
        \\ %y = sub i64 %seed, 2
        \\ br label %join
        \\join:
        \\ %v = phi i64 [ %x, %left ], [ %y, %right ]
        \\ store i64 %v, ptr %output
        \\ ret i64 %v
        \\}
    );
    defer module.deinit();
    try module.verify();
    var moving = std.testing.FailingAllocator.init(std.testing.allocator, .{ .resize_fail_index = 0 });
    try std.testing.checkAllAllocationFailures(moving.allocator(), checkIndexedPlanAllocation, .{module.functions.items[0]});
    const function = module.functions.items[0];
    const standalone = try analyzeStageTwoNoSpillEnvelope(std.testing.allocator, function);
    for ([_]bool{ false, true }) |consume| {
        try std.testing.checkAllAllocationFailures(moving.allocator(), checkFramePlanAllocation, .{ function, standalone, consume });
    }
    try module.verify();
}

test "preservation demand keeps final-use call arguments and excludes final-use clobbers" {
    const intervals = [_]SelectorValueInterval{
        .{ .name = "argument", .class = .gpr64, .bits = 64, .start = 0, .end = 2 },
        .{ .name = "result", .class = .gpr32, .bits = 32, .start = 2, .end = 4 },
        .{ .name = "pair", .class = .gpr128, .bits = 128, .start = 1, .end = 4 },
    };
    inline for (std.enums.values(PreservationDemand)) |demand| {
        var plan = SelectorAllocationPlan.init(std.testing.allocator);
        defer plan.deinit();
        try recordPreservationDemands(&plan, &intervals, &.{2}, demand);
        try std.testing.expectEqual(@as(usize, switch (demand) {
            .across_action, .fixed_scalar => 2,
            .call_arguments => 3,
            .store => 0,
        }), plan.preservation_spill_slots);
        try std.testing.expectEqual(demand == .call_arguments, plan.preservation_values.contains("argument"));
        try std.testing.expectEqual(demand == .across_action or demand == .call_arguments, plan.preservation_values.contains("pair"));
        try std.testing.expect(!plan.preservation_values.contains("result"));
    }
}

test "preservation demand matches independent site scans for mixed widths endpoints and repeated sites" {
    var random = std.Random.DefaultPrng.init(0x6af280e9);
    var names: [24][24]u8 = undefined;
    var intervals: [24]SelectorValueInterval = undefined;
    var positions: [16]usize = undefined;
    for (0..200) |trial| {
        const interval_count = random.random().uintLessThan(usize, intervals.len + 1);
        const site_count = random.random().uintLessThan(usize, positions.len + 1);
        for (intervals[0..interval_count], 0..) |*interval, index| {
            const start = random.random().uintLessThan(usize, 12);
            const end = start + random.random().uintLessThan(usize, 12);
            const wide = index % 3 == 0;
            interval.* = .{
                .name = try std.fmt.bufPrint(&names[index], "value-{d}", .{index}),
                .class = if (wide) .gpr128 else if (index % 2 == 0) .gpr32 else .gpr64,
                .bits = if (wide) 128 else if (index % 2 == 0) 32 else 64,
                .start = start,
                .end = if (trial % 7 == 0 and index == 0) std.math.maxInt(usize) else end,
            };
        }
        for (positions[0..site_count], 0..) |*position, index| {
            position.* = if (trial % 11 == 0 and index == 0) std.math.maxInt(usize) else random.random().uintLessThan(usize, 24);
        }
        std.mem.sort(usize, positions[0..site_count], {}, std.sort.asc(usize));
        inline for (std.enums.values(PreservationDemand)) |demand| {
            var expected = SelectorAllocationPlan.init(std.testing.allocator);
            defer expected.deinit();
            for (positions[0..site_count]) |position| {
                var live_slots: usize = 0;
                for (intervals[0..interval_count]) |interval| {
                    if (interval.start >= position) continue;
                    if (demand == .call_arguments) {
                        if (interval.end < position) continue;
                    } else if (interval.end <= position) continue;
                    if (demand == .store and (interval.start == 0 or
                        (interval.class != .gpr32 and interval.class != .gpr64))) continue;
                    live_slots += if (interval.bits > 64) @as(usize, 2) else 1;
                    if (demand != .fixed_scalar) try expected.preservation_values.put(interval.name, {});
                }
                expected.preservation_spill_slots = @max(expected.preservation_spill_slots, live_slots);
            }
            var actual = SelectorAllocationPlan.init(std.testing.allocator);
            defer actual.deinit();
            try recordPreservationDemands(&actual, intervals[0..interval_count], positions[0..site_count], demand);
            try std.testing.expectEqual(expected.preservation_spill_slots, actual.preservation_spill_slots);
            try std.testing.expectEqual(expected.preservation_values.count(), actual.preservation_values.count());
            var it = expected.preservation_values.keyIterator();
            while (it.next()) |name| try std.testing.expect(actual.preservation_values.contains(name.*));
        }
    }
}
