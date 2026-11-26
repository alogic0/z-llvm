const std = @import("std");
const ir = @import("../../../ir.zig");
const x86_64_machine = @import("../machine.zig");
const x86_64_types = @import("../types.zig");
const encoding = @import("../../../mc/encoding.zig");
const selector_types = @import("selector_types.zig");
const stage2_planning = @import("stage2_planning.zig");
const impl = @import("composed_selector_impl.zig");
const selector_state = @import("composed_selector_state.zig");
const selector_scalar = @import("composed_selector_scalar.zig");
const selector_cfg = @import("composed_selector_cfg.zig");
const selector_frame = @import("composed_selector_frame.zig");
const selector_memory = @import("composed_selector_memory.zig");

test "physical boundary checks every dead witness after either transaction restores the bindings" {
    const a = std.testing.allocator;
    const phi_loc = ValueLoc{ .scratch64 = .r8 };
    const table = ValueLoc{ .readonly_table_ptr = .{
        .storage = .{ .reg = .r9 },
        .symbol = "@table",
        .shape = @import("../constant_table.zig").Description.i16_128,
    } };
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        var machine = MachineFunction.init("mixed-dead", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        selector_state.beginPhysicalBindingFacts(&sel);
        sel.value_snapshot = .ready;
        sel.stack_frame_bytes = 64;
        sel.current_position = 5;
        var plan = SelectorAllocationPlan.init(a);
        defer plan.deinit();
        sel.allocation_plan = &plan;
        try selector_state.bindValueLoc(&sel, "acc", .rax);
        try selector_state.bindValueLoc(&sel, "phi", phi_loc);
        try selector_state.bindValueLoc(&sel, "table", table);
        try sel.phi_results.put("phi", {});
        try sel.phi_destinations.put("phi", phi_loc);
        try plan.interval_ends.put("acc", 4);
        try plan.interval_ends.put("phi", 5);
        try plan.interval_ends.put("table", 5);

        var tx = try Transaction.begin(&sel);
        defer tx.deinit();
        try std.testing.expect(selector_state.removeValueBinding(&sel, "phi"));
        try selector_state.bindValueLoc(&sel, "acc", .{ .spill64 = .slot8 });
        try selector_state.bindValueLoc(&sel, "table", .{ .arg64 = .rdi });
        try tx.rollback();
        try selector_state.spillLiveValuesForCfgBoundary(&sel);
        try std.testing.expectEqual(@as(usize, 0), machine.instructions.items.len);
        try std.testing.expect(sel.values.get("acc").?.loc == .rax);
        try std.testing.expectEqualDeep(table, sel.values.get("table").?.loc);
        try std.testing.expectEqualDeep(phi_loc, sel.phi_destinations.get("phi").?);

        // Missing interval ends are live even when all other witnesses are dead.
        try std.testing.expect(plan.interval_ends.remove("phi"));
        try selector_state.spillLiveValuesForCfgBoundary(&sel);
        try std.testing.expectEqual(@as(usize, 1), machine.instructions.items.len);
        try std.testing.expect(sel.values.get("phi").?.loc == .spill64);
        try std.testing.expectEqualDeep(sel.values.get("phi").?.loc, sel.phi_destinations.get("phi").?);
    }
}

test "physical boundary preserves a live alias when the last witness is dead or missing" {
    const a = std.testing.allocator;
    for ([_]ValueLoc{ .rax, .{ .scratch64 = .r9 } }) |loc| {
        for ([_]bool{ false, true }) |remove_last| {
            var machine = MachineFunction.init("alias-boundary", .{ .int = 64 });
            defer machine.deinit(a);
            var sel = ComposedBlockSelector.init(a, &machine);
            defer sel.deinit();
            selector_state.beginPhysicalBindingFacts(&sel);
            var plan = SelectorAllocationPlan.init(a);
            defer plan.deinit();
            sel.allocation_plan = &plan;
            sel.current_position = 3;
            sel.stack_frame_bytes = 64;
            try selector_state.bindValueLoc(&sel, "dead", .{ .arg64 = .r8 });
            try selector_state.bindValueLoc(&sel, "live", loc);
            try selector_state.bindValueLoc(&sel, "last", loc);
            try plan.interval_ends.put("dead", 3);
            try plan.interval_ends.put("live", 4);
            try plan.interval_ends.put("last", 2);
            if (remove_last) try std.testing.expect(selector_state.removeValueBinding(&sel, "last"));
            try selector_state.spillLiveValuesForCfgBoundary(&sel);
            try std.testing.expectEqual(@as(usize, 1), machine.instructions.items.len);
            try std.testing.expect(sel.values.get("live").?.loc == .spill64);
            try std.testing.expectEqualDeep(ValueLoc{ .arg64 = .r8 }, sel.values.get("dead").?.loc);
            if (!remove_last) try std.testing.expectEqualDeep(loc, sel.values.get("last").?.loc);
        }
    }
}

test "physical boundary falls back when dead scalar witnesses coexist with a live pair or XMM" {
    const a = std.testing.allocator;
    for ([_]ValueLoc{ .{ .arg128 = .{ .lo = .r8, .hi = .r9 } }, .{ .xmm = .{ .reg = .xmm7, .bits = 64 } } }) |live| {
        var machine = MachineFunction.init("mixed-fallback", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        selector_state.beginPhysicalBindingFacts(&sel);
        var plan = SelectorAllocationPlan.init(a);
        defer plan.deinit();
        sel.allocation_plan = &plan;
        sel.stack_frame_bytes = 64;
        try selector_state.bindValueLoc(&sel, "scalar", .{ .scratch64 = .rdi });
        try selector_state.bindValueLoc(&sel, "acc", .eax);
        try selector_state.bindValueLoc(&sel, "live", live);
        try plan.interval_ends.put("scalar", sel.current_position);
        try plan.interval_ends.put("acc", sel.current_position);
        try selector_state.spillLiveValuesForCfgBoundary(&sel);
        const stored = sel.values.get("live").?.loc;
        try std.testing.expect(if (live == .arg128) stored == .spill128 else stored == .spill_fp);
        try std.testing.expectEqualDeep(ValueLoc{ .scratch64 = .rdi }, sel.values.get("scalar").?.loc);
        try std.testing.expect(sel.values.get("acc").?.loc == .eax);
    }
}

test "accumulator commit readiness preserves raw reused names, conflicts and restored bindings" {
    const a = std.testing.allocator;
    const Case = enum { reused, reused_rax, extra_alias, absent, displaced, no_reuse, empty };
    const cases = [_]Case{ .reused, .reused_rax, .extra_alias, .absent, .displaced, .no_reuse, .empty };
    for ([_]bool{ false, true }) |tracked| {
        for (cases) |scenario| {
            var machine = MachineFunction.init("commit-readiness", .{ .int = 64 });
            defer machine.deinit(a);
            var sel = ComposedBlockSelector.init(a, &machine);
            defer sel.deinit();
            if (tracked) selector_state.beginPhysicalBindingFacts(&sel);
            var stored = "held".*;
            var query = stored;
            const has_reuse = scenario != .no_reuse and scenario != .empty;
            if (has_reuse) try selector_state.bindValueLoc(&sel, &stored, if (scenario == .reused_rax) .rax else .eax);

            var tx = try selector_state.AccumulatorDefinitionTransaction.begin(&sel);
            defer tx.deinit();
            try std.testing.expect(try tx.prepare(.preserve, if (has_reuse) .{ .reuse_source = &query } else .spill_live) == null);
            try tx.define("result", selector_state.AccumulatorDefinition.fullRax());
            switch (scenario) {
                .reused => {
                    // A nested value-use rollback restores the only EAX binding.
                    var nested = try @import("composed_selector_value_use_transaction.zig").ValueUseTransaction.begin(&sel);
                    defer nested.deinit();
                    try std.testing.expect(selector_state.removeValueBinding(&sel, &stored));
                    try selector_state.bindValueLoc(&sel, "other", .rax);
                    try nested.rollback();
                    try std.testing.expect(sel.values.getKey(&query).?.ptr == stored[0..].ptr);
                },
                .absent => {
                    try std.testing.expect(selector_state.removeValueBinding(&sel, &stored));
                    try selector_state.bindValueLoc(&sel, "other", .rax);
                },
                .displaced => {
                    try selector_state.bindValueLoc(&sel, &stored, .{ .scratch64 = .r8 });
                    try selector_state.bindValueLoc(&sel, "other", .rax);
                },
                .extra_alias => try selector_state.bindValueLoc(&sel, "\"held\"", .rax),
                .no_reuse => try selector_state.bindValueLoc(&sel, "other", .rax),
                .reused_rax, .empty => {},
            }
            if (scenario == .reused or scenario == .reused_rax or scenario == .empty) {
                try tx.commit();
                try std.testing.expect(sel.values.get("result").?.loc == .rax);
            } else {
                try std.testing.expectError(error.AccumulatorAliasConflict, tx.commit());
                try std.testing.expect(!sel.values.contains("result"));
                try std.testing.expect(!sel.values.contains("other"));
                if (has_reuse) try std.testing.expect(sel.values.get(&query).?.loc == .eax);
                if (tracked) try std.testing.expectEqual(@as(usize, @intFromBool(has_reuse)), sel.physical_binding_facts.accumulator);
            }
        }
    }
}

test "pure scalar register lookup preserves canonical key, aliases, ignored names and table storage" {
    const a = std.testing.allocator;
    for ([_]bool{ false, true }) |tracked| {
        var machine = MachineFunction.init("pure-scalar-lookup", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        if (tracked) selector_state.beginPhysicalBindingFacts(&sel);
        const lookup = selector_state.scalarNameInRegExcept;
        try std.testing.expect(lookup(&sel, .r8, null) == null);
        var table: selector_types.ReadOnlyTablePtrLoc = .{
            .storage = .{ .reg = .r8 },
            .symbol = "@table",
            .shape = @import("../constant_table.zig").Description.i16_128,
        };
        var original = "table".*;
        var equal = original;
        try selector_state.bindValueLoc(&sel, &original, .{ .arg32 = .r9 });
        try selector_state.bindValueLoc(&sel, &equal, .{ .readonly_table_ptr = table });
        equal[0] = 'X';
        try std.testing.expect(lookup(&sel, .r8, "other").?.ptr == original[0..].ptr);
        try std.testing.expect(lookup(&sel, .r8, "table") == null);
        try std.testing.expect(lookup(&sel, .r9, null) == null);

        try selector_state.bindValueLoc(&sel, "alias", .{ .scratch64 = .r8 });
        try selector_state.bindValueLoc(&sel, "pair", .{ .arg128 = .{ .lo = .r9, .hi = .r8 } });
        var it = sel.values.iterator();
        const first = while (it.next()) |entry| {
            if (entry.value_ptr.loc != .arg128) break entry.key_ptr.*;
        } else unreachable;
        const other = if (std.mem.eql(u8, first, "table")) "alias" else "table";
        try std.testing.expectEqualStrings(first, lookup(&sel, .r8, null).?);
        try std.testing.expectEqualStrings(other, lookup(&sel, .r8, first).?);
        try std.testing.expect(lookup(&sel, .r9, null) == null);
        try std.testing.expect(selector_state.removeValueBinding(&sel, "alias"));
        try std.testing.expect(lookup(&sel, .r8, null).?.ptr == original[0..].ptr);
        try std.testing.expect(selector_state.removeValueBinding(&sel, "pair"));
        try std.testing.expect(lookup(&sel, .r8, null).?.ptr == original[0..].ptr);

        // Pure register lookup never validates dependency liveness or requires a plan.
        try selector_state.bindValueLoc(&sel, "address", .{ .stack_i32_ptr = .{
            .disp = 1,
            .index = .{ .reg = .r8, .name = "table" },
        } });
        try std.testing.expect(lookup(&sel, .r8, null).?.ptr == original[0..].ptr);
        try std.testing.expect(lookup(&sel, .r8, "table") == null);
        table.storage = .{ .spill = .slot0 };
        try selector_state.bindValueLoc(&sel, &original, .{ .readonly_table_ptr = table });
        try std.testing.expect(lookup(&sel, .r8, null) == null);
    }
}

test "sole accumulator uses canonical bindings and exact liveness boundaries" {
    const a = std.testing.allocator;
    for ([_]bool{ false, true }) |tracked| {
        var machine = MachineFunction.init("sole-accumulator", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        if (tracked) selector_state.beginPhysicalBindingFacts(&sel);
        var plan = SelectorAllocationPlan.init(a);
        defer plan.deinit();
        var canonical = "held".*;
        var replacement = canonical;
        try selector_state.bindValueLoc(&sel, &canonical, .eax);
        try selector_state.bindValueLoc(&sel, &replacement, .rax);
        replacement[0] = 'X';
        const after = selector_state.liveAccumulatorNameAfterCurrent;
        const except = selector_state.liveAccumulatorNameExcept;
        try std.testing.expect(try after(&sel) == null);
        sel.allocation_plan = &plan;
        sel.current_position = 5;
        try std.testing.expect((try after(&sel)).?.ptr == canonical[0..].ptr);
        for ([_]usize{ 4, 5, 6 }) |end| {
            try plan.interval_ends.put(&canonical, end);
            try std.testing.expectEqual(end > 5, (try after(&sel)) != null);
            try std.testing.expectEqual(end >= 5, (try except(&sel, "other")) != null);
            try std.testing.expect(try except(&sel, "held") == null);
        }
        try plan.interval_ends.put(&canonical, 5);
        sel.preserve_current_position_values = true;
        try selector_state.dropExpiredAccumulatorBindings(&sel);
        try std.testing.expect(sel.values.contains("held"));
        sel.preserve_current_position_values = false;
        try sel.phi_results.put("held", {});
        try selector_state.dropExpiredAccumulatorBindings(&sel);
        try std.testing.expect(sel.values.contains("held"));
        try std.testing.expect(sel.phi_results.remove("held"));

        // A last-use accumulator operand remains resident through reuse preparation.
        var tx = try selector_state.AccumulatorDefinitionTransaction.begin(&sel);
        defer tx.deinit();
        try std.testing.expect(try tx.prepare(.preserve, .{ .reuse_source = "held" }) == null);
        try std.testing.expect(sel.values.contains("held"));
        try tx.rollback();
        try selector_state.dropExpiredAccumulatorBindings(&sel);
        try std.testing.expect(!sel.values.contains("held"));
        try std.testing.expect(try after(&sel) == null);
    }
}

test "sole accumulator preserves alias order and populated dependency errors" {
    const a = std.testing.allocator;
    var machine = MachineFunction.init("accumulator-aliases", .{ .int = 64 });
    defer machine.deinit(a);
    var sel = ComposedBlockSelector.init(a, &machine);
    defer sel.deinit();
    selector_state.beginPhysicalBindingFacts(&sel);
    var plan = SelectorAllocationPlan.init(a);
    defer plan.deinit();
    sel.allocation_plan = &plan;
    try selector_state.bindValueLoc(&sel, "a", .eax);
    try selector_state.bindValueLoc(&sel, "b", .rax);
    var it = sel.values.iterator();
    const first = it.next().?.key_ptr.*;
    const second = it.next().?.key_ptr.*;
    try std.testing.expectEqualStrings(first, (try selector_state.liveAccumulatorNameAfterCurrent(&sel)).?);
    try std.testing.expectEqualStrings(second, (try selector_state.liveAccumulatorNameExcept(&sel, first)).?);
    try std.testing.expect(selector_state.removeValueBinding(&sel, second));
    try std.testing.expect(sel.last_accumulator_name == null);
    try std.testing.expectEqualStrings(first, (try selector_state.liveAccumulatorNameAfterCurrent(&sel)).?);

    try selector_state.bindValueLoc(&sel, first, .rax);
    try selector_state.bindValueLoc(&sel, "index", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&sel, "owner", .{ .stack_i32_ptr = .{
        .disp = 0,
        .index = .{ .reg = .r8, .name = "index" },
    } });
    sel.allocation_plan = null;
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveAccumulatorNameAfterCurrent(&sel));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveAccumulatorNameExcept(&sel, first));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.dropExpiredAccumulatorBindings(&sel));
    try std.testing.expect(sel.values.contains(first));
}

test "sole accumulator survives failed publication and both rollback owners" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        const a = failing.allocator();
        var machine = MachineFunction.init("accumulator-restore", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        sel.value_snapshot = .ready;
        selector_state.beginPhysicalBindingFacts(&sel);
        var plan = SelectorAllocationPlan.init(a);
        defer plan.deinit();
        sel.allocation_plan = &plan;
        var canonical = "kept".*;
        try selector_state.bindValueLoc(&sel, &canonical, .rax);
        var names: [32][8]u8 = undefined;
        var i: usize = 0;
        while (sel.values.unmanaged.available != 0) : (i += 1) {
            const key = try std.fmt.bufPrint(&names[i], "{d}", .{i});
            try selector_state.bindValueLoc(&sel, key, .{ .spill64 = .slot0 });
        }
        var tx = try Transaction.begin(&sel);
        defer tx.deinit();
        failing.fail_index = failing.alloc_index;
        try std.testing.expectError(error.OutOfMemory, selector_state.bindValueLoc(&sel, "kept", .{ .scratch64 = .r8 }));
        failing.fail_index = std.math.maxInt(usize);
        try std.testing.expect(sel.last_accumulator_name.?.ptr == canonical[0..].ptr);
        try selector_state.bindValueLoc(&sel, "kept", .{ .spill64 = .slot0 });
        try std.testing.expect(sel.last_accumulator_name == null);
        try selector_state.bindValueLoc(&sel, "transient", .eax);
        try tx.rollback();
        try std.testing.expect(!sel.values.contains("transient"));
        try std.testing.expect(sel.last_accumulator_name.?.ptr == canonical[0..].ptr);
        try std.testing.expect((try selector_state.liveAccumulatorNameAfterCurrent(&sel)).?.ptr == canonical[0..].ptr);
    }
}

test "generic cfg selector snapshot workspace preserves nested snapshots and reuses released storage" {
    var machine = MachineFunction.init("snapshot-workspace", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.value_snapshot = .ready;
    selector_state.beginPhysicalBindingFacts(&selector);
    try selector_state.bindValueLoc(&selector, "root", .rax);
    const Transaction = @import("composed_selector_value_use_transaction.zig").ValueUseTransaction;
    {
        var outer = try Transaction.begin(&selector);
        defer outer.deinit();
        try selector_state.bindValueLoc(&selector, "outer", .{ .scratch64 = .r8 });
        {
            var inner = try selector_state.AccumulatorDefinitionTransaction.begin(&selector);
            defer inner.deinit();
            try selector_state.bindValueLoc(&selector, "root", .{ .spill64 = .slot0 });
            try inner.rollback();
            try std.testing.expectEqual(ValueLoc.rax, selector_state.valueLoc(&selector, "root").?);
            try std.testing.expectEqual(ValueLoc{ .scratch64 = .r8 }, selector_state.valueLoc(&selector, "outer").?);
        }
        try outer.rollback();
        try std.testing.expectEqual(ValueLoc.rax, selector_state.valueLoc(&selector, "root").?);
        try std.testing.expect(selector_state.valueLoc(&selector, "outer") == null);
    }
    const buffers = selector.value_snapshot_buffers.buffers.items.len;
    {
        var reused = try Transaction.begin(&selector);
        defer reused.deinit();
        try std.testing.expectEqual(buffers, selector.value_snapshot_buffers.buffers.items.len);
        _ = selector_state.removeValueBinding(&selector, "root");
        try reused.rollback();
        try std.testing.expectEqual(ValueLoc.rax, selector_state.valueLoc(&selector, "root").?);
    }
}

const ValueTransaction = @import("composed_selector_value_use_transaction.zig").ValueUseTransaction;

test "generic cfg selector deferred snapshot preserves colliding bucket order across rollback" {
    try checkSnapshotCollisionOrder(ValueTransaction);
    try checkSnapshotCollisionOrder(selector_state.AccumulatorDefinitionTransaction);
}

fn checkSnapshotCollisionOrder(comptime Transaction: type) !void {
    var machine = MachineFunction.init("snapshot-order", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var eager = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer eager.deinit();
    var tracked = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer tracked.deinit();
    tracked.value_snapshot = .ready;

    try tracked.values.ensureTotalCapacity(8);
    try eager.values.ensureTotalCapacity(8);
    // Force a cluster and remove its first key. The next key enters its
    // tombstone ahead of older bindings, so truncating the iterator is wrong.
    const mask = tracked.values.capacity() - 1;
    var storage: [5][20]u8 = undefined;
    var names: [5][]const u8 = undefined;
    var i: usize = 0;
    var n: usize = 0;
    while (i < names.len) : (n += 1) {
        const name = try std.fmt.bufPrint(&storage[i], "bucket-{d}", .{n});
        if ((std.hash_map.hashString(name) & mask) != 1) continue;
        names[i] = name;
        i += 1;
    }
    for ([_]*ComposedBlockSelector{ &eager, &tracked }) |sel| {
        for (names[0..3]) |name| try selector_state.bindValueLoc(sel, name, .rax);
        try std.testing.expect(selector_state.removeValueBinding(sel, names[0]));
        var tx = try Transaction.begin(sel);
        defer tx.deinit();
        try selector_state.bindValueLoc(sel, names[3], .eax);
        if (sel == &tracked) try std.testing.expectEqualStrings(names[3], sel.value_snapshot.pending.inserted.?);
        try selector_state.bindValueLoc(sel, names[4], .eax);
        if (sel == &tracked) try std.testing.expect(sel.value_snapshot == .ready);
        try selector_state.bindValueLoc(sel, names[1], .eax);
        try std.testing.expect(selector_state.removeValueBinding(sel, names[2]));
        try tx.rollback();
        const restored = if (Transaction == ValueTransaction) tx.snapshot.values else tx.values;
        try std.testing.expectEqual(@as(usize, 2), restored.len);
        for (restored, names[1..3]) |entry, expected| {
            try std.testing.expectEqualStrings(expected, entry.name);
            try std.testing.expectEqual(ValueLoc.rax, entry.binding.loc);
        }
    }
    var old = eager.values.iterator();
    var actual = tracked.values.iterator();
    while (old.next()) |expected| {
        const entry = actual.next() orelse return error.MissingBinding;
        try std.testing.expectEqualStrings(expected.key_ptr.*, entry.key_ptr.*);
        try std.testing.expectEqualDeep(expected.value_ptr.*, entry.value_ptr.*);
    }
    try std.testing.expect(actual.next() == null);
}

test "generic cfg selector deferred snapshot preserves nested transaction owners" {
    var machine = MachineFunction.init("snapshot-owners", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var sel = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer sel.deinit();
    sel.value_snapshot = .ready;
    try selector_state.bindValueLoc(&sel, "root", .rax);
    {
        var outer = try ValueTransaction.begin(&sel);
        defer outer.deinit();
        try outer.seal();
        try outer.prepare();
        try outer.materializeAll();
        var inner = try ValueTransaction.begin(&sel);
        defer inner.deinit();
        try std.testing.expect(sel.value_snapshot.pending.entries.ptr == inner.snapshot.values.ptr);
        try outer.commit();
        try std.testing.expect(sel.value_snapshot.pending.entries.ptr == inner.snapshot.values.ptr);
        try selector_state.bindValueLoc(&sel, "temporary", .eax);
        // Deinitializing the active inner transaction rolls its insertion back.
    }
    try std.testing.expect(!sel.values.contains("temporary"));
    {
        var acc = try selector_state.AccumulatorDefinitionTransaction.begin(&sel);
        defer acc.deinit();
        try selector_state.bindValueLoc(&sel, "between", .eax);
        var inner = try ValueTransaction.begin(&sel);
        defer inner.deinit();
        try selector_state.bindValueLoc(&sel, "temporary", .eax);
        try acc.rollback();
        try std.testing.expect(sel.value_snapshot == .ready);
        try std.testing.expect(!sel.values.contains("between"));
        try inner.rollback();
        try std.testing.expect(sel.values.contains("between"));
        try std.testing.expect(!sel.values.contains("temporary"));
    }
    // A commit on the current pending buffer discards the copy and keeps
    // the new binding. Subsequent transactions may reuse its reserved space.
    {
        var committed = try ValueTransaction.begin(&sel);
        defer committed.deinit();
        try committed.seal();
        try committed.prepare();
        try committed.materializeAll();
        try selector_state.bindValueLoc(&sel, "committed", .eax);
        try committed.commit();
        try std.testing.expect(sel.value_snapshot == .ready);
    }
    try std.testing.expect(sel.values.contains("committed"));
}

test "generic cfg selector deferred snapshot survives failed nested begin and rehashing reserve" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const alloc = failing.allocator();
    var machine = MachineFunction.init("snapshot-failures", .{ .int = 64 });
    defer machine.deinit(alloc);
    var sel = ComposedBlockSelector.init(alloc, &machine);
    defer sel.deinit();
    sel.value_snapshot = .ready;
    try selector_state.bindValueLoc(&sel, "root", .rax);
    var key_storage: [32][8]u8 = undefined;
    var i: usize = 0;
    while (sel.values.unmanaged.available > 1) : (i += 1) {
        const key = try std.fmt.bufPrint(&key_storage[i], "{d}", .{i});
        try selector_state.bindValueLoc(&sel, key, .eax);
    }
    const count = sel.values.count();
    const cap = sel.values.capacity();
    for ([_]enum { nested, replace, grow }{ .nested, .replace, .grow }) |scenario| {
        var tx = try ValueTransaction.begin(&sel);
        defer tx.deinit();
        try selector_state.bindValueLoc(&sel, "last", .eax);
        try std.testing.expect(sel.value_snapshot == .pending);
        try std.testing.expectEqual(@as(u32, 0), sel.values.unmanaged.available);
        failing.fail_index = failing.alloc_index;
        switch (scenario) {
            .nested => try std.testing.expectError(error.OutOfMemory, ValueTransaction.begin(&sel)),
            .replace => try std.testing.expectError(error.OutOfMemory, selector_state.bindValueLoc(&sel, "root", .eax)),
            .grow => {
                failing.fail_index = std.math.maxInt(usize);
                try selector_state.bindValueLoc(&sel, "root", .eax);
                try std.testing.expect(sel.values.capacity() > cap);
            },
        }
        failing.fail_index = std.math.maxInt(usize);
        try std.testing.expect(sel.value_snapshot == .ready);
        try tx.rollback();
        try std.testing.expectEqual(count, sel.values.count());
        try std.testing.expectEqual(ValueLoc.rax, sel.values.get("root").?.loc);
        try std.testing.expect(!sel.values.contains("last"));
    }
}

test "generic cfg selector manual value snapshot preserves direct binding writes" {
    var machine = MachineFunction.init("manual-snapshot", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var sel = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer sel.deinit();
    selector_state.beginPhysicalBindingFacts(&sel);
    try selector_state.bindValueLoc(&sel, "root", .rax);
    var tx = try ValueTransaction.begin(&sel);
    defer tx.deinit();
    sel.values.getPtr("root").?.loc = .eax;
    try tx.rollback();
    try std.testing.expectEqual(ValueLoc.rax, sel.values.get("root").?.loc);
}

test "generic cfg selector accumulator commit discards only its own deferred capture" {
    const Accumulator = selector_state.AccumulatorDefinitionTransaction;
    inline for (.{ Accumulator, ValueTransaction }) |Inner| {
        var machine = MachineFunction.init("accumulator-nested", .{ .int = 64 });
        defer machine.deinit(std.testing.allocator);
        var sel = ComposedBlockSelector.init(std.testing.allocator, &machine);
        defer sel.deinit();
        selector_state.beginPhysicalBindingFacts(&sel);
        sel.value_snapshot = .ready;
        try selector_state.bindValueLoc(&sel, "seed", .{ .scratch64 = .r8 });
        var outer = try Accumulator.begin(&sel);
        defer outer.deinit();
        try std.testing.expect(sel.value_snapshot.pending.entries.ptr == outer.values.ptr);
        try std.testing.expectError(error.AccumulatorCommitWithoutDefinition, outer.commit());
        try std.testing.expect(sel.value_snapshot.pending.entries.ptr == outer.values.ptr);
        try std.testing.expect(try outer.prepare(.preserve, .spill_live) == null);
        try outer.define("result", .fullRax());
        const before = sel.physical_binding_facts;
        {
            var inner = try Inner.begin(&sel);
            defer inner.deinit();
            const buffer = if (Inner == Accumulator) inner.values else inner.snapshot.values;
            try std.testing.expect(sel.value_snapshot.pending.entries.ptr == buffer.ptr);
            try outer.commit();
            try std.testing.expect(sel.value_snapshot.pending.entries.ptr == buffer.ptr);
            try std.testing.expectEqualStrings("result", sel.value_snapshot.pending.inserted.?);
            try std.testing.expectEqual(ValueLoc.rax, sel.values.get("result").?.loc);
            try std.testing.expect(sel.accumulator_domain.occupantFor(.rax) != null);
            // An abandoned active child still restores its own pre-commit state.
        }
        try std.testing.expect(!sel.values.contains("result"));
        try std.testing.expect(sel.accumulator_domain.occupantFor(.rax) == null);
        try std.testing.expectEqualDeep(before, sel.physical_binding_facts);
        try std.testing.expect(sel.value_snapshot == .ready);
        var result = try Accumulator.begin(&sel);
        defer result.deinit();
        try std.testing.expect(try result.prepare(.preserve, .spill_live) == null);
        try result.define("narrow", .zeroExtending(32));
        try result.commit();
        try std.testing.expect(sel.value_snapshot == .ready);
        try std.testing.expectEqual(ValueLoc.eax, sel.values.get("narrow").?.loc);
        try std.testing.expectEqual(sel.values.get("narrow").?, sel.accumulator_domain.occupantFor(.eax).?.binding);
    }
}

test "generic cfg selector deferred accumulator commit restores state on reserve failure" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const alloc = failing.allocator();
    var machine = MachineFunction.init("accumulator-reserve", .{ .int = 64 });
    defer machine.deinit(alloc);
    var sel = ComposedBlockSelector.init(alloc, &machine);
    defer sel.deinit();
    selector_state.beginPhysicalBindingFacts(&sel);
    sel.value_snapshot = .ready;
    try selector_state.bindValueLoc(&sel, "kept", .{ .scratch64 = .r9 });
    var storage: [32][8]u8 = undefined;
    var i: usize = 0;
    while (sel.values.unmanaged.available != 0) : (i += 1) {
        const name = try std.fmt.bufPrint(&storage[i], "{d}", .{i});
        try selector_state.bindValueLoc(&sel, name, .{ .spill64 = .slot0 });
    }
    const count = sel.values.count();
    const next_vreg = sel.next_virtual_reg;
    const facts = sel.physical_binding_facts;
    const flags = sel.eflags.snapshot();
    var tx = try selector_state.AccumulatorDefinitionTransaction.begin(&sel);
    defer tx.deinit();
    try std.testing.expect(try tx.prepare(.preserve, .spill_live) == null);
    try tx.define("failed", .fullRax());
    try std.testing.expect(sel.value_snapshot == .pending);
    failing.fail_index = failing.alloc_index;
    try std.testing.expectError(error.OutOfMemory, tx.commit());
    try std.testing.expectError(error.AccumulatorTransactionClosed, tx.rollback());
    try std.testing.expect(sel.value_snapshot == .ready);
    try std.testing.expectEqual(count, sel.values.count());
    try std.testing.expect(!sel.values.contains("failed"));
    try std.testing.expectEqual(next_vreg, sel.next_virtual_reg);
    try std.testing.expectEqualDeep(facts, sel.physical_binding_facts);
    try std.testing.expectEqualDeep(flags, sel.eflags.snapshot());
    try std.testing.expect(sel.accumulator_domain.occupantFor(.rax) == null);
    try std.testing.expectEqual(@as(usize, 0), machine.instructions.items.len);
}

fn snapshotWorkspaceAllocationCase(allocator: std.mem.Allocator) !void {
    var pool: selector_types.ValueSnapshotBuffers = .{};
    defer pool.deinit(allocator);
    const first = try pool.acquire(allocator, 2);
    defer pool.release(first);
    first[0] = .{ .name = "retained", .binding = .{ .vreg = .{ .index = 0, .class = .gpr64, .bits = 64 }, .loc = .rax } };
    {
        const nested = try pool.acquire(allocator, 32);
        defer pool.release(nested);
        try std.testing.expect(first.ptr != nested.ptr);
    }
    const grown = try pool.acquire(allocator, 1024);
    defer pool.release(grown);
    try std.testing.expect(first.ptr != grown.ptr);
    try std.testing.expectEqualStrings("retained", first[0].name);
    try std.testing.expectEqual(ValueLoc.rax, first[0].binding.loc);
}
test "generic cfg selector snapshot workspace allocation failures preserve active snapshots" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, snapshotWorkspaceAllocationCase, .{});
}

test "generic cfg selector physical emptiness facts survive both transaction rollbacks" {
    var machine = MachineFunction.init("binding-facts", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector_state.beginPhysicalBindingFacts(&selector);
    try selector_state.bindValueLoc(&selector, "narrow", .eax);
    try selector_state.bindValueLoc(&selector, "wide", .rax);
    try selector_state.bindValueLoc(&selector, "scalar", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&selector, "pair", .{ .arg128 = .{ .lo = .rdi, .hi = .rsi } });
    try selector_state.bindValueLoc(&selector, "fp", .{ .xmm = .{ .reg = .xmm0, .bits = 64 } });
    const before = selector.physical_binding_facts;
    try std.testing.expectEqual(@as(usize, 2), before.accumulator);
    try std.testing.expectEqual(@as(usize, 1), before.scalar[@backingInt(x86_64_types.ArgReg.r8)]);
    try std.testing.expect(!before.pairEmpty(.rdi) and !before.pairEmpty(.rsi));
    try std.testing.expect(!before.xmmEmpty(.xmm0));
    {
        var transaction = try @import("composed_selector_value_use_transaction.zig").ValueUseTransaction.begin(&selector);
        defer transaction.deinit();
        try selector_state.bindValueLoc(&selector, "narrow", .{ .spill64 = .slot0 });
        _ = selector_state.removeValueBinding(&selector, "wide");
        try selector_state.bindValueLoc(&selector, "scalar", .{ .spill64 = .slot1 });
        try std.testing.expect(selector.physical_binding_facts.accumulatorEmpty());
        try std.testing.expect(selector.physical_binding_facts.scalarEmpty(.r8));
        try transaction.rollback();
        try std.testing.expectEqualDeep(before, selector.physical_binding_facts);
    }
    {
        var transaction = try selector_state.AccumulatorDefinitionTransaction.begin(&selector);
        defer transaction.deinit();
        _ = selector_state.removeValueBinding(&selector, "pair");
        _ = selector_state.removeValueBinding(&selector, "fp");
        try std.testing.expect(selector.physical_binding_facts.pairEmpty(.rdi));
        try std.testing.expect(selector.physical_binding_facts.xmmEmpty(.xmm0));
        try transaction.rollback();
        try std.testing.expectEqualDeep(before, selector.physical_binding_facts);
    }
    for ([_][]const u8{ "narrow", "wide", "scalar", "pair", "fp" }) |name| _ = selector_state.removeValueBinding(&selector, name);
    try std.testing.expect(selector.physical_binding_facts.accumulatorEmpty());
    try std.testing.expect(selector.physical_binding_facts.scalarEmpty(.r8));
    try std.testing.expect(selector.physical_binding_facts.pairEmpty(.rdi));
    try std.testing.expect(selector.physical_binding_facts.xmmEmpty(.xmm0));
}

const MachineFunction = impl.MachineFunction;
const ComposedBlockSelector = impl.ComposedBlockSelector;
const ValueLoc = selector_types.ValueLoc;
const VirtualRegMetadata = selector_types.VirtualRegMetadata;
const pair_a = selector_types.pair_a;
const pair_b = selector_types.pair_b;
const PlannedValueAssignment = stage2_planning.PlannedValueAssignment;
const SelectorAllocationPlan = stage2_planning.SelectorAllocationPlan;
const SelectorValueInterval = stage2_planning.SelectorValueInterval;
const SpillSlotAssignment = stage2_planning.SpillSlotAssignment;
const allocateSelectorIntervals = stage2_planning.allocateSelectorIntervals;
const stage2SpillReservedBytes = stage2_planning.stage2SpillReservedBytes;
const selectorValueMetadata = stage2_planning.selectorValueMetadata;

test "generic cfg selector scratch availability accounts for register aliases and indexed stack pointers" {
    for ([_]bool{ false, true }) |tracked| {
        var machine = MachineFunction.init("scratch-availability", .{ .int = 64 });
        defer machine.deinit(std.testing.allocator);
        var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
        defer selector.deinit();
        if (tracked) selector_state.beginPhysicalBindingFacts(&selector);
        const free = selector_state.scratchRegIsProvenFree;

        try selector_state.bindValueLoc(&selector, "pair", .{ .arg128 = .{ .lo = .rdi, .hi = .rsi } });
        try selector_state.bindValueLoc(&selector, "alias", .{ .scratch32 = .rdi });
        try std.testing.expect(!free(&selector, .rdi) and !free(&selector, .rsi));
        try std.testing.expect(selector_state.removeValueBinding(&selector, "pair"));
        try std.testing.expect(!free(&selector, .rdi) and free(&selector, .rsi));

        var table: selector_types.ReadOnlyTablePtrLoc = .{
            .storage = .{ .reg = .r9 },
            .symbol = "@table",
            .shape = @import("../constant_table.zig").Description.i16_128,
        };
        try selector_state.bindValueLoc(&selector, "table", .{ .readonly_table_ptr = table });
        try std.testing.expect(!free(&selector, .r9));
        table.storage = .{ .spill = .slot0 };
        try selector_state.bindValueLoc(&selector, "table", .{ .readonly_table_ptr = table });
        try std.testing.expect(free(&selector, .r9));

        // An indexed pointer reserves its index register even without a scalar binding.
        try selector_state.bindValueLoc(&selector, "address", .{ .stack_i32_ptr = .{
            .disp = 4,
            .index = .{ .reg = .r8, .name = "index" },
        } });
        try std.testing.expect(!free(&selector, .r8));
        try std.testing.expect(free(&selector, .rcx));
        try selector_state.bindValueLoc(&selector, "index", .{ .arg64 = .r8 });
        try std.testing.expect(!free(&selector, .r8));
        {
            var transaction = try @import("composed_selector_value_use_transaction.zig").ValueUseTransaction.begin(&selector);
            defer transaction.deinit();
            try std.testing.expect(selector_state.removeValueBinding(&selector, "address"));
            try std.testing.expect(!free(&selector, .r8));
            try std.testing.expect(selector_state.removeValueBinding(&selector, "index"));
            try std.testing.expect(free(&selector, .r8));
            try transaction.rollback();
        }
        try std.testing.expect(selector_state.removeValueBinding(&selector, "index"));
        try std.testing.expect(!free(&selector, .r8));
        {
            var transaction = try selector_state.AccumulatorDefinitionTransaction.begin(&selector);
            defer transaction.deinit();
            try selector_state.bindValueLoc(&selector, "address", .{ .stack_i32_ptr = .{ .disp = 4 } });
            try std.testing.expect(free(&selector, .r8));
            try transaction.rollback();
        }
        try std.testing.expect(!free(&selector, .r8));
    }
}

test "generic cfg selector register conflict status distinguishes empty, expired and live aliases" {
    for ([_]bool{ false, true }) |tracked| {
        var machine = MachineFunction.init("register-conflicts", .{ .int = 64 });
        defer machine.deinit(std.testing.allocator);
        var plan = SelectorAllocationPlan.init(std.testing.allocator);
        defer plan.deinit();
        var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
        defer selector.deinit();
        if (tracked) selector_state.beginPhysicalBindingFacts(&selector);
        selector.current_position = 2;
        try selector_state.bindValueLoc(&selector, "pair", .{ .scratch128 = .{ .lo = .rdi, .hi = .r8 } });
        try plan.interval_ends.put("pair", 1);
        try std.testing.expectEqual(@as(?bool, null), selector_state.regConflictStatus(&selector, .rdi));
        selector.allocation_plan = &plan;
        try std.testing.expectEqual(@as(?bool, true), selector_state.regConflictStatus(&selector, .rdi));
        try std.testing.expectEqual(@as(?bool, true), selector_state.regConflictStatus(&selector, .r8));

        try selector_state.bindValueLoc(&selector, "alias", .{ .arg32 = .r8 });
        try plan.interval_ends.put("alias", 2);
        try std.testing.expectEqual(@as(?bool, false), selector_state.regConflictStatus(&selector, .r8));
        try std.testing.expectEqual(@as(?bool, true), selector_state.regConflictStatus(&selector, .rdi));
        var table: selector_types.ReadOnlyTablePtrLoc = .{
            .storage = .{ .reg = .r9 },
            .symbol = "@table",
            .shape = @import("../constant_table.zig").Description.i16_128,
        };
        try selector_state.bindValueLoc(&selector, "table", .{ .readonly_table_ptr = table });
        // A register-backed table with no interval has an unresolved conflict.
        try std.testing.expectEqual(@as(?bool, false), selector_state.regConflictStatus(&selector, .r9));
        try std.testing.expectEqual(@as(?bool, null), selector_state.regConflictStatus(&selector, .rcx));

        var transaction = try @import("composed_selector_value_use_transaction.zig").ValueUseTransaction.begin(&selector);
        defer transaction.deinit();
        table.storage = .{ .spill = .slot0 };
        try selector_state.bindValueLoc(&selector, "table", .{ .readonly_table_ptr = table });
        try std.testing.expect(selector_state.removeValueBinding(&selector, "alias"));
        try std.testing.expectEqual(@as(?bool, null), selector_state.regConflictStatus(&selector, .r9));
        try std.testing.expectEqual(@as(?bool, true), selector_state.regConflictStatus(&selector, .r8));
        try transaction.rollback();
        try std.testing.expectEqual(@as(?bool, false), selector_state.regConflictStatus(&selector, .r9));
        try std.testing.expectEqual(@as(?bool, false), selector_state.regConflictStatus(&selector, .r8));
    }
}

test "generic cfg selector physical boundary spills occupied register classes with tracked and untracked facts" {
    const table: selector_types.ReadOnlyTablePtrLoc = .{
        .storage = .{ .reg = .r9 },
        .symbol = "@table",
        .shape = @import("../constant_table.zig").Description.i16_128,
    };
    var spilled_table = table;
    spilled_table.storage = .{ .spill = .slot0 };
    const Case = struct { initial: ValueLoc, spilled: ValueLoc };
    const cases = [_]Case{
        .{ .initial = .rax, .spilled = .{ .spill64 = .slot0 } },
        .{ .initial = .{ .scratch64 = .r9 }, .spilled = .{ .spill64 = .slot0 } },
        .{ .initial = .{ .arg128 = .{ .lo = .r8, .hi = .r9 } }, .spilled = .{ .spill128 = .{ .lo = .slot0, .hi = .slot2 } } },
        .{ .initial = .{ .xmm = .{ .reg = .xmm7, .bits = 64 } }, .spilled = .{ .spill_fp = .{ .frame_index = .slot0, .bits = 64 } } },
        .{ .initial = .{ .readonly_table_ptr = table }, .spilled = .{ .readonly_table_ptr = spilled_table } },
    };
    for ([_]bool{ false, true }) |tracked| {
        for (cases) |case| {
            var machine = MachineFunction.init("boundary-spill", .{ .int = 64 });
            defer machine.deinit(std.testing.allocator);
            var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
            defer selector.deinit();
            var plan = SelectorAllocationPlan.init(std.testing.allocator);
            defer plan.deinit();
            selector.allocation_plan = &plan;
            selector.stack_frame_bytes = 64;
            selector.current_position = 2;
            if (tracked) selector_state.beginPhysicalBindingFacts(&selector);
            try selector_state.bindValueLoc(&selector, "value", case.initial);
            try std.testing.expect(!selector.physical_binding_facts.allRegistersEmpty());

            try plan.interval_ends.put("value", 2);
            try selector_state.spillLiveValuesForCfgBoundary(&selector);
            try std.testing.expectEqual(@as(usize, 0), machine.instructions.items.len);
            try std.testing.expectEqualDeep(case.initial, selector_state.valueLoc(&selector, "value").?);

            try plan.interval_ends.put("value", 3);
            try selector_state.spillLiveValuesForCfgBoundary(&selector);
            try std.testing.expectEqualDeep(case.spilled, selector_state.valueLoc(&selector, "value").?);
            try std.testing.expectEqual(tracked, selector.physical_binding_facts.allRegistersEmpty());
            const emitted: usize = if (case.spilled == .spill128) 2 else 1;
            try std.testing.expectEqual(emitted, machine.instructions.items.len);
            try selector_state.spillLiveValuesForCfgBoundary(&selector);
            try std.testing.expectEqual(emitted, machine.instructions.items.len);
        }
    }
}

test "generic cfg selector physical boundary spills mixed bindings in iterator order" {
    const table: selector_types.ReadOnlyTablePtrLoc = .{
        .storage = .{ .reg = .r9 },
        .symbol = "@table",
        .shape = @import("../constant_table.zig").Description.i16_128,
    };
    var table_in_memory = table;
    table_in_memory.storage = .{ .spill = .slot10 };
    for ([_]bool{ false, true }) |with_dependency| {
        var machine = MachineFunction.init("mixed-boundary", .{ .int = 64 });
        defer machine.deinit(std.testing.allocator);
        var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
        defer selector.deinit();
        var plan = SelectorAllocationPlan.init(std.testing.allocator);
        defer plan.deinit();
        selector.allocation_plan = &plan;
        selector.current_position = 2;
        selector.stack_frame_bytes = 64;
        selector_state.beginPhysicalBindingFacts(&selector);
        const Binding = struct { name: []const u8, loc: ValueLoc, end: usize };
        const bindings = [_]Binding{
            .{ .name = "memory-table", .loc = .{ .readonly_table_ptr = table_in_memory }, .end = 4 },
            .{ .name = "value", .loc = .{ .scratch64 = .r8 }, .end = 3 },
            .{ .name = "index", .loc = .{ .arg64 = .rdi }, .end = 2 },
            .{ .name = "dead-spill", .loc = .{ .spill64 = .slot8 }, .end = 1 },
            .{ .name = "register-table", .loc = .{ .readonly_table_ptr = table }, .end = 4 },
        };
        for (bindings) |binding| {
            try selector_state.bindValueLoc(&selector, binding.name, binding.loc);
            try plan.interval_ends.put(binding.name, binding.end);
        }
        if (with_dependency) {
            // A live address keeps its expired index in the spill population.
            try selector_state.bindValueLoc(&selector, "address", .{ .stack_i32_ptr = .{
                .disp = 4,
                .index = .{ .reg = .rdi, .name = "index" },
            } });
            try plan.interval_ends.put("address", 4);
        }

        // Each spill reserves space before replacing its binding. Keep iterator order stable.
        try selector.values.ensureUnusedCapacity(1);
        var expected: [3]x86_64_machine.Instruction = undefined;
        var count: usize = 0;
        var keys = selector.values.keyIterator();
        while (keys.next()) |name| {
            const reg: x86_64_types.ArgReg = if (std.mem.eql(u8, name.*, "value"))
                .r8
            else if (std.mem.eql(u8, name.*, "register-table"))
                .r9
            else if (with_dependency and std.mem.eql(u8, name.*, "index"))
                .rdi
            else
                continue;
            expected[count] = .{ .spill_arg64_rsp = .{ .reg = reg, .frame_index = selector_state.spillFrameIndex(count) } };
            count += 1;
        }
        try std.testing.expectEqual(@as(usize, if (with_dependency) 3 else 2), count);
        try selector_state.spillLiveValuesForCfgBoundary(&selector);
        try std.testing.expectEqualSlices(x86_64_machine.Instruction, expected[0..count], machine.instructions.items);
        try std.testing.expectEqualDeep(table_in_memory, selector_state.valueLoc(&selector, "memory-table").?.readonly_table_ptr);
        try std.testing.expectEqual(ValueLoc{ .spill64 = .slot8 }, selector_state.valueLoc(&selector, "dead-spill").?);
        if (!with_dependency)
            try std.testing.expectEqual(ValueLoc{ .arg64 = .rdi }, selector_state.valueLoc(&selector, "index").?);
    }
}

test "generic cfg selector physical boundary validates populated dependencies with zero register occupants" {
    var machine = MachineFunction.init("boundary-dependencies", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector_state.beginPhysicalBindingFacts(&selector);
    try selector_state.bindValueLoc(&selector, "index", .{ .spill64 = .slot0 });
    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index" },
    } });
    try std.testing.expect(selector.physical_binding_facts.allRegistersEmpty());
    try std.testing.expectEqual(@as(usize, 1), selector.address_dependencies.count());
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.spillLiveValuesForCfgBoundary(&selector));

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    selector.allocation_plan = &plan;
    try plan.interval_ends.put("index", 1);
    try std.testing.expectError(error.AddressDependencyMissingOwnerPlanEntry, selector_state.spillLiveValuesForCfgBoundary(&selector));
    try plan.interval_ends.put("pointer", 4);
    try selector_state.spillLiveValuesForCfgBoundary(&selector);
    try std.testing.expect(selector_state.removeValueBinding(&selector, "index"));
    try std.testing.expectError(error.AddressDependencyMissingBinding, selector_state.spillLiveValuesForCfgBoundary(&selector));
    try std.testing.expectEqual(@as(usize, 0), machine.instructions.items.len);
}

test "generic cfg selector virtual register metadata follows assignment class" {
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .gpr32, .bits = 32 }, selector_state.virtualRegMetadata(.eax));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .gpr64, .bits = 64 }, selector_state.virtualRegMetadata(.rax));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .gpr128, .bits = 128 }, selector_state.virtualRegMetadata(.{ .scratch128 = pair_a }));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .stack_object, .bits = 0 }, selector_state.virtualRegMetadata(.{ .stack_i32_array = .{
        .base_disp = 16,
        .len = 4,
    } }));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .stack_pointer, .bits = 64 }, selector_state.virtualRegMetadata(.{ .stack_i32_ptr = .{ .disp = 16 } }));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .fp16, .bits = 16 }, selector_state.virtualRegMetadata(.{ .xmm = .{ .reg = .xmm0, .bits = 16 } }));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .fp32, .bits = 32 }, selector_state.virtualRegMetadata(.{ .xmm = .{ .reg = .xmm1, .bits = 32 } }));
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .fp64, .bits = 64 }, selector_state.virtualRegMetadata(.{ .spill_fp = .{ .frame_index = .slot0, .bits = 64 } }));
}

test "generic cfg selector state authority owns scratch XMM and value-bit queries" {
    var machine = MachineFunction.init("state-queries", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("source", 1);
    try plan.interval_ends.put("live-alias", 3);
    try plan.interval_ends.put("live-xmm", 3);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 2;
    try selector_state.bindValueLoc(&selector, "source", .{ .scratch64 = .r8 });

    try std.testing.expectEqual(
        @as(?x86_64_types.ArgReg, .r8),
        selector_state.reusableScratch64RegForInPlace(&selector, .{ .named = "source" }),
    );
    const spill_source = selector_state.spillScratch64SourceForInPlace(&selector, .{ .named = "source" }).?;
    try std.testing.expectEqualStrings("source", spill_source.name);
    try std.testing.expectEqual(x86_64_types.ArgReg.r8, spill_source.reg);
    try std.testing.expectEqual(@as(?u16, 64), selector_state.valueBits(&selector, "source"));
    try std.testing.expect(selector_state.valueBits(&selector, "missing") == null);

    try selector_state.bindValueLoc(&selector, "live-alias", .{ .scratch32 = .r8 });
    try std.testing.expect(selector_state.reusableScratch64RegForInPlace(&selector, .{ .named = "source" }) == null);
    try std.testing.expect(selector_state.spillScratch64SourceForInPlace(&selector, .{ .named = "source" }) == null);

    try selector_state.bindValueLoc(&selector, "live-xmm", .{ .xmm = .{ .reg = .xmm2, .bits = 64 } });
    try std.testing.expect(!try selector_state.xmmRegAvailable(&selector, .xmm2));
    try std.testing.expect(try selector_state.xmmRegAvailable(&selector, .xmm1));
}

test "generic cfg selector derives supported FP classes from types" {
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .fp16, .bits = 16 }, selectorValueMetadata(.half).?);
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .fp32, .bits = 32 }, selectorValueMetadata(.float).?);
    try std.testing.expectEqual(VirtualRegMetadata{ .class = .fp64, .bits = 64 }, selectorValueMetadata(.double).?);
    try std.testing.expect(selectorValueMetadata(.x86_fp80) == null);
    try std.testing.expect(selectorValueMetadata(.fp128) == null);
}

test "generic cfg selector allocates GPR and XMM classes independently" {
    const intervals = [_]SelectorValueInterval{
        .{ .name = "g0", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "f0", .class = .fp16, .bits = 16, .start = 0, .end = 10 },
        .{ .name = "f1", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
        .{ .name = "f2", .class = .fp64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "f3", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
        .{ .name = "f4", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
        .{ .name = "f5", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
        .{ .name = "f6", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
        .{ .name = "f7", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
        .{ .name = "f8", .class = .fp32, .bits = 32, .start = 0, .end = 10 },
    };
    var plan = try allocateSelectorIntervals(std.testing.allocator, intervals[0..]);
    defer plan.deinit();

    try std.testing.expectEqual(PlannedValueAssignment{ .gpr64 = .rdi }, plan.assignment("g0").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .fp16 = .xmm0 }, plan.assignment("f0").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .fp32 = .xmm7 }, plan.assignment("f7").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .spill = 0 }, plan.assignment("f8").?);
    try std.testing.expectEqual(@as(usize, 1), plan.spill_slots);
}

test "generic cfg selector spills half values through the shared frame" {
    var machine = MachineFunction.init("spill-half", .half);
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.stack_frame_bytes = 24;
    try selector_state.bindValueLoc(&selector, "value", .{ .xmm = .{ .reg = .xmm2, .bits = 16 } });

    try std.testing.expect((try selector_state.spillValue(&selector, "value")) == null);
    try std.testing.expectEqual(ValueLoc{ .spill_fp = .{ .frame_index = .slot0, .bits = 16 } }, selector_state.valueLoc(&selector, "value").?);
    try std.testing.expectEqual(x86_64_machine.Instruction{ .spill_xmm32_rsp = .{ .frame_index = .slot0, .reg = .xmm2 } }, machine.instructions.items[0]);
}

test "generic cfg selector preserves live XMM values across calls" {
    var machine = MachineFunction.init("call-spill-fp", .float);
    defer machine.deinit(std.testing.allocator);
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("live", 3);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 1;
    selector.stack_frame_bytes = 24;
    try selector_state.bindValueLoc(&selector, "live", .{ .xmm = .{ .reg = .xmm3, .bits = 32 } });

    try std.testing.expect((try selector_state.spillLiveCallerClobbersForCall(&selector)) == null);
    try std.testing.expectEqual(ValueLoc{ .spill_fp = .{ .frame_index = .slot0, .bits = 32 } }, selector_state.valueLoc(&selector, "live").?);
    try std.testing.expectEqual(x86_64_machine.Instruction{ .spill_xmm32_rsp = .{ .frame_index = .slot0, .reg = .xmm3 } }, machine.instructions.items[0]);
}

test "generic cfg selector materializes planned FP registers and spills" {
    var machine = MachineFunction.init("move-fp", .double);
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.stack_frame_bytes = 24;

    try selector_state.materializeLocIntoLoc(&selector, .{ .xmm = .{ .reg = .xmm2, .bits = 64 } }, .{ .spill_fp = .{ .frame_index = .slot0, .bits = 64 } });
    try selector_state.materializeLocIntoLoc(&selector, .{ .spill_fp = .{ .frame_index = .slot0, .bits = 64 } }, .{ .xmm = .{ .reg = .xmm4, .bits = 64 } });
    try std.testing.expectEqualSlices(x86_64_machine.Instruction, &.{
        .{ .spill_xmm64_rsp = .{ .frame_index = .slot0, .reg = .xmm2 } },
        .{ .reload_xmm64_rsp = .{ .frame_index = .slot0, .reg = .xmm4 } },
    }, machine.instructions.items);
}

test "generic cfg selector consumes matching no-spill planned result locations" {
    var machine = MachineFunction.init("planned", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.assignments.put("kept", .{ .gpr64 = .rcx });
    try plan.assignments.put("deferred", .{ .gpr64 = .rdx });

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;

    try selector_state.bindResultLoc(&selector, "kept", .{ .scratch64 = .rcx });
    try std.testing.expectEqual(ValueLoc{ .scratch64 = .rcx }, selector_state.valueLoc(&selector, "kept").?);

    try selector_state.bindResultLoc(&selector, "deferred", .{ .scratch64 = .r8 });
    try std.testing.expectEqual(ValueLoc{ .scratch64 = .r8 }, selector_state.valueLoc(&selector, "deferred").?);
    try std.testing.expectEqual(@as(usize, 0), machine.instructions.items.len);
}

test "generic cfg selector expires planned intervals before register reuse" {
    var machine = MachineFunction.init("planned-reuse", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.assignments.put("old", .{ .gpr64 = .rdi });
    try plan.interval_ends.put("old", 1);
    try plan.assignments.put("new", .{ .gpr64 = .rdi });
    try plan.interval_ends.put("new", 2);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.enable_expired_plan_register_reuse = true;
    selector.current_position = 2;

    try selector_state.bindValueLoc(&selector, "old", .{ .arg64 = .rdi });
    try selector_state.bindValueLoc(&selector, "source", .{ .scratch64 = .rcx });

    try selector_state.expireExpiredBindings(&selector);
    try std.testing.expectEqual(ValueLoc{ .arg64 = .rdi }, selector_state.valueLoc(&selector, "old").?);

    try selector_state.bindResultLoc(&selector, "new", .{ .scratch64 = .rcx });
    try std.testing.expectEqual(ValueLoc{ .scratch64 = .rdi }, selector_state.valueLoc(&selector, "new").?);
    try std.testing.expectEqual(@as(usize, 1), machine.instructions.items.len);
    try std.testing.expectEqual(x86_64_machine.Instruction{ .mov_arg64_arg = .{ .dst = .rdi, .src = .rcx } }, machine.instructions.items[0]);
}

test "generic cfg selector routes i128 trunc through planned expired register" {
    var machine = MachineFunction.init("planned-trunc", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.assignments.put("old", .{ .gpr64 = .r8 });
    try plan.interval_ends.put("old", 1);
    try plan.assignments.put("lo", .{ .gpr64 = .r8 });
    try plan.interval_ends.put("lo", 2);
    try plan.interval_ends.put("wide", 2);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.enable_expired_plan_register_reuse = true;
    selector.current_position = 2;

    try selector_state.bindValueLoc(&selector, "old", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&selector, "wide", .{ .arg128 = .{ .lo = .rdi, .hi = .rsi } });

    try selector_state.expireExpiredBindings(&selector);
    const diagnostic = try selector_scalar.lowerCast(&selector, "lo", .{
        .op = .trunc,
        .from_ty = .{ .int = 128 },
        .value = .{ .named = "wide" },
        .to_ty = .{ .int = 64 },
    });
    try std.testing.expect(diagnostic == null);
    try std.testing.expectEqual(ValueLoc{ .scratch64 = .r8 }, selector_state.valueLoc(&selector, "lo").?);
    try std.testing.expectEqual(@as(usize, 1), machine.instructions.items.len);
    try std.testing.expectEqual(x86_64_machine.Instruction{ .mov_arg64_arg = .{ .dst = .r8, .src = .rdi } }, machine.instructions.items[0]);
}

test "generic cfg selector allocation plan reuses expired registers deterministically" {
    const intervals = [_]SelectorValueInterval{
        .{ .name = "a", .class = .gpr64, .bits = 64, .start = 0, .end = 1 },
        .{ .name = "b", .class = .gpr64, .bits = 64, .start = 2, .end = 3 },
    };
    var plan = try allocateSelectorIntervals(std.testing.allocator, intervals[0..]);
    defer plan.deinit();

    try std.testing.expectEqual(@as(usize, 0), plan.spill_slots);
    try std.testing.expectEqual(PlannedValueAssignment{ .gpr64 = .rdi }, plan.assignment("a").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .gpr64 = .rdi }, plan.assignment("b").?);
    try std.testing.expectEqual(@as(usize, 1), plan.intervalEnd("a").?);
    try std.testing.expectEqual(@as(usize, 3), plan.intervalEnd("b").?);
}

test "generic cfg selector allocation plan spills beyond register pool" {
    const intervals = [_]SelectorValueInterval{
        .{ .name = "v0", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "v1", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "v2", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "v3", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "v4", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "v5", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "v6", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
    };
    var plan = try allocateSelectorIntervals(std.testing.allocator, intervals[0..]);
    defer plan.deinit();

    try std.testing.expectEqual(@as(usize, 1), plan.spill_slots);
    try std.testing.expectEqual(PlannedValueAssignment{ .gpr64 = .rdi }, plan.assignment("v0").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .gpr64 = .rsi }, plan.assignment("v1").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .spill = 0 }, plan.assignment("v6").?);
}

test "generic cfg selector allocation plan reserves two slots for pair spills" {
    const intervals = [_]SelectorValueInterval{
        .{ .name = "a0", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "a1", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "a2", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "a3", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "a4", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "a5", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
        .{ .name = "zwide", .class = .gpr128, .bits = 128, .start = 0, .end = 10 },
        .{ .name = "zzscalar", .class = .gpr64, .bits = 64, .start = 0, .end = 10 },
    };
    var plan = try allocateSelectorIntervals(std.testing.allocator, intervals[0..]);
    defer plan.deinit();

    try std.testing.expectEqual(@as(usize, 3), plan.spill_slots);
    try std.testing.expectEqual(PlannedValueAssignment{ .spill = 0 }, plan.assignment("zwide").?);
    try std.testing.expectEqual(PlannedValueAssignment{ .spill = 2 }, plan.assignment("zzscalar").?);
}

test "generic cfg selector preserves current-position accumulator on phi edges" {
    var machine = MachineFunction.init("current-position-phi-source", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("incoming", 3);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 3;
    selector.stack_frame_bytes = 24;
    selector.preserve_current_position_values = true;
    try selector_state.bindValueLoc(&selector, "incoming", .eax);

    try selector_state.clobberAccumulator(&selector);

    try std.testing.expectEqual(ValueLoc{ .spill64 = .slot0 }, selector_state.valueLoc(&selector, "incoming").?);
    try std.testing.expectEqualSlices(x86_64_machine.Instruction, &.{
        .{ .spill_eax_rsp = .slot0 },
    }, machine.instructions.items);
}

test "generic cfg selector preserves every live GPR alias across a call" {
    var machine = MachineFunction.init("call-gpr-aliases", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    const names = [_][]const u8{ "pointer", "bits", "narrow", "pair", "pair_alias" };
    for (names) |name| try plan.interval_ends.put(name, 10);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 1;
    selector.stack_frame_bytes = 256;
    try selector_state.bindValueLoc(&selector, "pointer", .{ .scratch64 = .rcx });
    try selector_state.bindValueLoc(&selector, "bits", .{ .scratch64 = .rcx });
    try selector_state.bindValueLoc(&selector, "narrow", .{ .scratch32 = .rcx });
    try selector_state.bindValueLoc(&selector, "pair", .{ .scratch128 = .{ .lo = .rdi, .hi = .rsi } });
    try selector_state.bindValueLoc(&selector, "pair_alias", .{ .scratch128 = .{ .lo = .rdi, .hi = .rsi } });
    try std.testing.expect((try selector_state.spillLiveCallerClobbersForCall(&selector)) == null);
    for (names[0..3]) |name| try std.testing.expect(selector_state.valueLoc(&selector, name).? == .spill64);
    for (names[3..]) |name| try std.testing.expect(selector_state.valueLoc(&selector, name).? == .spill128);
    try std.testing.expect(try selector_state.liveScalarNameInReg(&selector, .rcx) == null);
    try std.testing.expect(try selector_state.livePairNameContainingReg(&selector, .rdi) == null);
}

fn journalKey(storage: []u8, prefix: []const u8, slot: usize, mask: usize) ![]const u8 {
    var n: usize = 0;
    while (true) : (n += 1) {
        const name = try std.fmt.bufPrint(storage, "{s}-{d}", .{ prefix, n });
        if ((std.hash_map.hashString(name) & mask) == slot) return name;
    }
}

test "deferred overwrite restores the original binding in bucket order for both owners" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        for (0..3) |index| {
            for ([_]bool{ false, true }) |insert| {
                const a = std.testing.allocator;
                var machine = MachineFunction.init("overwrite-order", .{ .int = 64 });
                defer machine.deinit(a);
                var sel = ComposedBlockSelector.init(a, &machine);
                defer sel.deinit();
                selector_state.beginPhysicalBindingFacts(&sel);
                sel.value_snapshot = .ready;
                try sel.values.ensureTotalCapacity(8);
                var storage: [5][32]u8 = undefined;
                const mask = sel.values.capacity() - 1;
                var original: [3]selector_types.ValueSnapshotEntry = undefined;
                for (&original, 0..) |*saved, i| {
                    const key = try journalKey(&storage[i], "key", i * 2 + 1, mask);
                    try selector_state.bindValueLoc(&sel, key, .rax);
                    saved.* = .{ .name = key, .binding = sel.values.get(key).? };
                }
                const facts = sel.physical_binding_facts;
                const old = original[index];
                const equal_name = storage[3][0..old.name.len];
                @memcpy(equal_name, old.name);
                const entry = sel.values.getEntry(old.name).?;
                var tx = try Transaction.begin(&sel);
                defer tx.deinit();
                try selector_state.bindValueLoc(&sel, equal_name, .eax);
                try std.testing.expectEqual(@intFromPtr(entry.key_ptr), sel.value_snapshot.pending.original_key_slot.?);
                try std.testing.expect(sel.value_snapshot.pending.inserted == null);
                try std.testing.expect(sel.values.getEntry(equal_name).?.key_ptr.*.ptr == old.name.ptr);
                try std.testing.expectEqual(ValueLoc.eax, sel.values.get(equal_name).?.loc);
                if (insert) {
                    const key = try journalKey(&storage[4], "fresh", 0, mask);
                    try selector_state.bindValueLoc(&sel, key, .{ .scratch64 = .r8 });
                    try std.testing.expect(sel.value_snapshot.pending.inserted.?.ptr == key.ptr);
                }
                try tx.rollback();
                const snapshot = if (Transaction == ValueTransaction) tx.snapshot.values else tx.values;
                var restored = sel.values.iterator();
                for (original, snapshot) |expected, saved| {
                    const actual = restored.next().?;
                    try std.testing.expect(expected.name.ptr == saved.name.ptr and expected.name.ptr == actual.key_ptr.*.ptr);
                    try std.testing.expectEqualDeep(expected.binding, saved.binding);
                    try std.testing.expectEqualDeep(expected.binding, actual.value_ptr.*);
                }
                try std.testing.expect(restored.next() == null);
                try std.testing.expectEqualDeep(facts, sel.physical_binding_facts);
            }
        }
    }
}

test "deferred overwrite materializes before conflicting writes and foreign restore" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Outer| {
        const Inner = if (Outer == ValueTransaction) selector_state.AccumulatorDefinitionTransaction else ValueTransaction;
        const Action = enum { write_again, remove, insert_then_overwrite_new, insert_then_overwrite_original, second_insert, nested };
        for (std.enums.values(Action)) |action| {
            const a = std.testing.allocator;
            var machine = MachineFunction.init("overwrite-conflict", .{ .int = 64 });
            defer machine.deinit(a);
            var sel = ComposedBlockSelector.init(a, &machine);
            defer sel.deinit();
            sel.value_snapshot = .ready;
            try sel.values.ensureTotalCapacity(8);
            try selector_state.bindValueLoc(&sel, "old", .rax);
            {
                var outer = try Outer.begin(&sel);
                defer outer.deinit();
                if (action == .insert_then_overwrite_new or action == .insert_then_overwrite_original) {
                    try selector_state.bindValueLoc(&sel, "new", .eax);
                    try selector_state.bindValueLoc(&sel, if (action == .insert_then_overwrite_new) "new" else "old", .{ .scratch64 = .r8 });
                } else {
                    try selector_state.bindValueLoc(&sel, "old", .eax);
                    try std.testing.expect(sel.value_snapshot == .pending);
                    switch (action) {
                        .write_again => try selector_state.bindValueLoc(&sel, "old", .{ .scratch64 = .r8 }),
                        .remove => try std.testing.expect(selector_state.removeValueBinding(&sel, "old")),
                        .second_insert => {
                            try selector_state.bindValueLoc(&sel, "new", .eax);
                            try selector_state.bindValueLoc(&sel, "other", .rax);
                        },
                        .nested => {
                            var inner = try Inner.begin(&sel);
                            defer inner.deinit();
                            try selector_state.bindValueLoc(&sel, "old", .{ .scratch64 = .r8 });
                            try outer.rollback();
                            try std.testing.expectEqual(ValueLoc.rax, sel.values.get("old").?.loc);
                            try inner.rollback();
                            try std.testing.expectEqual(ValueLoc.eax, sel.values.get("old").?.loc);
                        },
                        .insert_then_overwrite_new, .insert_then_overwrite_original => unreachable,
                    }
                }
                try std.testing.expect(sel.value_snapshot == .ready);
            }
            try std.testing.expectEqual(@as(usize, 1), sel.values.count());
            const expected: ValueLoc = if (action == .nested) .eax else .rax;
            try std.testing.expectEqual(expected, sel.values.get("old").?.loc);
        }
    }
}

test "deferred overwrite flushes before a full map reserve fails" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        const a = failing.allocator();
        var machine = MachineFunction.init("overwrite-reserve", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        sel.value_snapshot = .ready;
        try selector_state.bindValueLoc(&sel, "old", .rax);
        var storage: [32][8]u8 = undefined;
        var i: usize = 0;
        while (sel.values.unmanaged.available > 1) : (i += 1) {
            try selector_state.bindValueLoc(&sel, try std.fmt.bufPrint(&storage[i], "{d}", .{i}), .rax);
        }
        var tx = try Transaction.begin(&sel);
        defer tx.deinit();
        try selector_state.bindValueLoc(&sel, "old", .eax);
        try selector_state.bindValueLoc(&sel, "new", .eax);
        try std.testing.expect(sel.value_snapshot == .pending and sel.values.unmanaged.available == 0);
        failing.fail_index = failing.alloc_index;
        try std.testing.expectError(error.OutOfMemory, selector_state.bindValueLoc(&sel, "old", .rax));
        failing.fail_index = std.math.maxInt(usize);
        try std.testing.expect(sel.value_snapshot == .ready);
        try std.testing.expectEqual(ValueLoc.eax, sel.values.get("old").?.loc);
        try tx.rollback();
        try std.testing.expectEqual(ValueLoc.rax, sel.values.get("old").?.loc);
        try std.testing.expect(!sel.values.contains("new"));
    }
}

test "deferred removal restores original key backing and bucket order for both transaction owners" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        for (0..3) |removed_index| {
            for ([_]enum { none, distinct_slot, reused_slot, equal_spelling }{ .none, .distinct_slot, .reused_slot, .equal_spelling }) |replacement| {
                const a = std.testing.allocator;
                var machine = MachineFunction.init("removal-order", .{ .int = 64 });
                defer machine.deinit(a);
                var sel = ComposedBlockSelector.init(a, &machine);
                defer sel.deinit();
                sel.value_snapshot = .ready;
                selector_state.beginPhysicalBindingFacts(&sel);
                try sel.values.ensureTotalCapacity(8);
                const mask = sel.values.capacity() - 1;
                var storage: [4][32]u8 = undefined;
                var names: [3][]const u8 = undefined;
                for (&names, 0..) |*item, i| {
                    item.* = try journalKey(&storage[i], "original", i * 2 + 1, mask);
                    try selector_state.bindValueLoc(&sel, item.*, .rax);
                }
                const before_facts = sel.physical_binding_facts;
                var original: [3]selector_types.ValueSnapshotEntry = undefined;
                var it = sel.values.iterator();
                for (&original) |*saved| {
                    const entry = it.next().?;
                    saved.* = .{ .name = entry.key_ptr.*, .binding = entry.value_ptr.* };
                }
                const name = names[removed_index];
                const slot = @intFromPtr(sel.values.getEntry(name).?.key_ptr);
                const alias = storage[3][0..name.len];
                @memcpy(alias, name);
                var tx = try Transaction.begin(&sel);
                defer tx.deinit();
                try std.testing.expect(selector_state.removeValueBinding(&sel, alias));
                try std.testing.expectEqual(slot, sel.value_snapshot.pending.original_key_slot.?);
                if (replacement != .none) {
                    const key = switch (replacement) {
                        .distinct_slot => try journalKey(&storage[3], "next", 7, mask),
                        .reused_slot => try journalKey(&storage[3], "next", removed_index * 2 + 1, mask),
                        .equal_spelling => alias,
                        .none => unreachable,
                    };
                    try selector_state.bindValueLoc(&sel, key, .eax);
                    const added = sel.values.getEntry(key).?;
                    try std.testing.expectEqual(replacement != .distinct_slot, @intFromPtr(added.key_ptr) == slot);
                    try std.testing.expect(added.key_ptr.*.ptr == key.ptr);
                    try std.testing.expect(sel.value_snapshot == .pending);
                }
                try tx.rollback();
                const snapshot = if (Transaction == ValueTransaction) tx.snapshot.values else tx.values;
                try std.testing.expectEqual(original.len, snapshot.len);
                for (snapshot, original) |restored, expected| {
                    try std.testing.expect(restored.name.ptr == expected.name.ptr);
                    try std.testing.expectEqualDeep(expected.binding, restored.binding);
                    try std.testing.expect(sel.values.getEntry(expected.name).?.key_ptr.*.ptr == expected.name.ptr);
                }
                try std.testing.expectEqual(original.len, sel.values.count());
                try std.testing.expectEqualDeep(before_facts, sel.physical_binding_facts);
            }
        }
    }
}

test "deferred removal materializes before a second mutation or nested transaction" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Outer| {
        const Inner = if (Outer == ValueTransaction) selector_state.AccumulatorDefinitionTransaction else ValueTransaction;
        for ([_]enum { insert_first, remove_twice, overwrite, remove_inserted, nested }{ .insert_first, .remove_twice, .overwrite, .remove_inserted, .nested }) |action| {
            const a = std.testing.allocator;
            var machine = MachineFunction.init("removal-fallback", .{ .int = 64 });
            defer machine.deinit(a);
            var sel = ComposedBlockSelector.init(a, &machine);
            defer sel.deinit();
            sel.value_snapshot = .ready;
            try sel.values.ensureTotalCapacity(8);
            try selector_state.bindValueLoc(&sel, "old", .rax);
            try selector_state.bindValueLoc(&sel, "kept", .eax);
            {
                var outer = try Outer.begin(&sel);
                defer outer.deinit(); // An active transaction restores the original bindings.
                if (action == .insert_first) try selector_state.bindValueLoc(&sel, "new", .eax);
                try std.testing.expect(selector_state.removeValueBinding(&sel, "old"));
                switch (action) {
                    .insert_first => {},
                    .remove_twice => try std.testing.expect(selector_state.removeValueBinding(&sel, "kept")),
                    .overwrite => try selector_state.bindValueLoc(&sel, "kept", .rax),
                    .remove_inserted => {
                        try selector_state.bindValueLoc(&sel, "new", .rax);
                        try std.testing.expect(selector_state.removeValueBinding(&sel, "new"));
                    },
                    .nested => {
                        var inner = try Inner.begin(&sel);
                        defer inner.deinit();
                        try std.testing.expect(selector_state.removeValueBinding(&sel, "kept"));
                        // Restoring an older capture first must materialize the child's own removal.
                        try outer.rollback();
                        try std.testing.expect(sel.values.contains("old") and sel.values.contains("kept"));
                        try inner.rollback();
                        try std.testing.expect(!sel.values.contains("old") and sel.values.contains("kept"));
                    },
                }
                try std.testing.expect(sel.value_snapshot == .ready);
            }
            if (action != .nested) {
                try std.testing.expectEqual(@as(usize, 2), sel.values.count());
                try std.testing.expectEqual(ValueLoc.rax, sel.values.get("old").?.loc);
                try std.testing.expectEqual(ValueLoc.eax, sel.values.get("kept").?.loc);
            }
        }
    }
}

test "deferred removal materializes before failed reserves and growth" {
    for ([_]enum { nested_oom, reserve_oom, rehash }{ .nested_oom, .reserve_oom, .rehash }) |action| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        const a = failing.allocator();
        var machine = MachineFunction.init("removal-growth", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        sel.value_snapshot = .ready;
        try selector_state.bindValueLoc(&sel, "original", .rax);
        var keys: [32][8]u8 = undefined;
        var n: usize = 0;
        while (sel.values.unmanaged.available != 0) : (n += 1) {
            const name = try std.fmt.bufPrint(&keys[n], "{d}", .{n});
            try selector_state.bindValueLoc(&sel, name, .eax);
        }
        const count = sel.values.count();
        const capacity = sel.values.capacity();
        var tx = try ValueTransaction.begin(&sel);
        defer tx.deinit();
        try std.testing.expect(selector_state.removeValueBinding(&sel, "original"));
        try selector_state.bindValueLoc(&sel, "temporary", .eax);
        try std.testing.expect(sel.value_snapshot == .pending);
        try std.testing.expectEqual(@as(u32, 0), sel.values.unmanaged.available);
        if (action != .rehash) failing.fail_index = failing.alloc_index;
        switch (action) {
            .nested_oom => try std.testing.expectError(error.OutOfMemory, selector_state.AccumulatorDefinitionTransaction.begin(&sel)),
            .reserve_oom => try std.testing.expectError(error.OutOfMemory, selector_state.bindValueLoc(&sel, "later", .rax)),
            .rehash => {
                try selector_state.bindValueLoc(&sel, "later", .rax);
                try std.testing.expect(sel.values.capacity() > capacity);
            },
        }
        failing.fail_index = std.math.maxInt(usize);
        try std.testing.expect(sel.value_snapshot == .ready);
        try tx.rollback();
        try std.testing.expectEqual(count, sel.values.count());
        try std.testing.expectEqual(ValueLoc.rax, sel.values.get("original").?.loc);
        try std.testing.expect(!sel.values.contains("temporary") and !sel.values.contains("later"));
    }
}

test "deferred removal of the sole binding survives abandonment or commits for either owner" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        for ([_]bool{ false, true }) |commit| {
            const a = std.testing.allocator;
            var machine = MachineFunction.init("sole-removal", .{ .int = 64 });
            defer machine.deinit(a);
            var sel = ComposedBlockSelector.init(a, &machine);
            defer sel.deinit();
            sel.value_snapshot = .ready;
            try selector_state.bindValueLoc(&sel, "old", .{ .scratch64 = .r8 });
            {
                var tx = try Transaction.begin(&sel);
                defer tx.deinit();
                if (Transaction == ValueTransaction) {
                    try tx.seal();
                    try tx.prepare();
                    try tx.materializeAll();
                } else {
                    try std.testing.expect(try tx.prepare(.preserve, .spill_live) == null);
                    try tx.define("result", .fullRax());
                }
                try std.testing.expect(selector_state.removeValueBinding(&sel, "old"));
                try std.testing.expect(sel.value_snapshot == .pending);
                if (commit) try tx.commit();
            }
            try std.testing.expectEqual(!commit, sel.values.contains("old"));
            try std.testing.expectEqual(commit and Transaction != ValueTransaction, sel.values.contains("result"));
            try std.testing.expect(sel.value_snapshot == .ready);
        }
    }
}

test "sole scalar register queries use canonical names and preserve interval boundaries" {
    const a = std.testing.allocator;
    const live = selector_state.liveScalarNameInRegExcept;
    const conflict = selector_state.regConflictStatus;
    for ([_]bool{ false, true }) |tracked| {
        var machine = MachineFunction.init("sole-scalar", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        if (tracked) selector_state.beginPhysicalBindingFacts(&sel);
        var plan = SelectorAllocationPlan.init(a);
        defer plan.deinit();
        var original = "held".*;
        var equal = original;
        var table: selector_types.ReadOnlyTablePtrLoc = .{
            .storage = .{ .reg = .r8 },
            .symbol = "@table",
            .shape = @import("../constant_table.zig").Description.i16_128,
        };
        try selector_state.bindValueLoc(&sel, &original, .{ .arg32 = .r9 });
        try selector_state.bindValueLoc(&sel, &equal, .{ .readonly_table_ptr = table });
        equal[0] = 'X'; // The canonical map still borrows original.
        try std.testing.expect(conflict(&sel, .r8) == null);
        try std.testing.expect(try live(&sel, .r8, null) == null);
        sel.allocation_plan = &plan;
        sel.current_position = 5;
        try std.testing.expectEqual(@as(?bool, false), conflict(&sel, .r8)); // Unknown interval.
        try std.testing.expect((try live(&sel, .r8, null)).?.ptr == original[0..].ptr);
        try std.testing.expect(try live(&sel, .r8, "held") == null);
        try std.testing.expect(conflict(&sel, .r9) == null);
        for ([_]usize{ 4, 5, 6 }) |end| {
            try plan.interval_ends.put(&original, end);
            try std.testing.expectEqual(@as(?bool, end < 5), conflict(&sel, .r8));
            try std.testing.expectEqual(end > 5, (try live(&sel, .r8, "another")) != null);
        }
        // A second scalar prevents trusting the last writer. Only the older name is live.
        try selector_state.bindValueLoc(&sel, "alias", .{ .scratch32 = .r8 });
        try plan.interval_ends.put("alias", 4);
        try std.testing.expect((try live(&sel, .r8, null)).?.ptr == original[0..].ptr);
        try std.testing.expect(try live(&sel, .r8, "held") == null);
        try std.testing.expect(selector_state.removeValueBinding(&sel, "alias"));
        try std.testing.expect(sel.last_scalar_names[@backingInt(x86_64_types.ArgReg.r8)] == null);
        try std.testing.expect((try live(&sel, .r8, null)).?.ptr == original[0..].ptr);
        // A live pair conflicts even though the scalar expired. Either pair limb counts.
        try plan.interval_ends.put(&original, 1);
        try selector_state.bindValueLoc(&sel, "pair", .{ .arg128 = .{ .lo = .rdi, .hi = .r8 } });
        try plan.interval_ends.put("pair", 6);
        try std.testing.expectEqual(@as(?bool, false), conflict(&sel, .rdi));
        try std.testing.expectEqual(@as(?bool, false), conflict(&sel, .r8));
        try std.testing.expect(try live(&sel, .r8, null) == null);
        table.storage = .{ .spill = .slot0 };
        try selector_state.bindValueLoc(&sel, &original, .{ .readonly_table_ptr = table });
        try std.testing.expect(selector_state.removeValueBinding(&sel, "pair"));
        try std.testing.expect(conflict(&sel, .r8) == null);
    }
}

test "sole scalar register lookup preserves populated dependency errors even when ignored" {
    const a = std.testing.allocator;
    var machine = MachineFunction.init("sole-dependency", .{ .int = 64 });
    defer machine.deinit(a);
    var sel = ComposedBlockSelector.init(a, &machine);
    defer sel.deinit();
    selector_state.beginPhysicalBindingFacts(&sel);
    try selector_state.bindValueLoc(&sel, "index", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&sel, "owner", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index" },
    } });
    const live = selector_state.liveScalarNameInRegExcept;
    try std.testing.expectError(error.AddressDependencyMissingPlan, live(&sel, .r8, "index"));
    var plan = SelectorAllocationPlan.init(a);
    defer plan.deinit();
    sel.allocation_plan = &plan;
    sel.current_position = 3;
    try plan.interval_ends.put("index", 1);
    try std.testing.expectError(error.AddressDependencyMissingOwnerPlanEntry, live(&sel, .r8, "index"));
    try plan.interval_ends.put("owner", 4);
    try std.testing.expectEqualStrings("index", (try live(&sel, .r8, null)).?);
    try std.testing.expect(try live(&sel, .r8, "index") == null);
}

test "sole scalar register witnesses survive failed reserve and rebuild from either rollback" {
    inline for (.{ ValueTransaction, selector_state.AccumulatorDefinitionTransaction }) |Transaction| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
        const a = failing.allocator();
        var machine = MachineFunction.init("sole-rollback", .{ .int = 64 });
        defer machine.deinit(a);
        var sel = ComposedBlockSelector.init(a, &machine);
        defer sel.deinit();
        sel.value_snapshot = .ready;
        selector_state.beginPhysicalBindingFacts(&sel);
        var plan = SelectorAllocationPlan.init(a);
        defer plan.deinit();
        sel.allocation_plan = &plan;
        var original = "kept".*;
        try selector_state.bindValueLoc(&sel, &original, .{ .scratch64 = .r8 });
        var storage: [32][8]u8 = undefined;
        var n: usize = 0;
        while (sel.values.unmanaged.available != 0) : (n += 1) {
            const key = try std.fmt.bufPrint(&storage[n], "{d}", .{n});
            try selector_state.bindValueLoc(&sel, key, .{ .spill64 = .slot0 });
        }
        var tx = try Transaction.begin(&sel);
        defer tx.deinit();
        failing.fail_index = failing.alloc_index;
        try std.testing.expectError(error.OutOfMemory, selector_state.bindValueLoc(&sel, "kept", .{ .scratch64 = .r9 }));
        failing.fail_index = std.math.maxInt(usize);
        const live = selector_state.liveScalarNameInRegExcept;
        try std.testing.expect((try live(&sel, .r8, null)).?.ptr == original[0..].ptr);
        try std.testing.expect(try live(&sel, .r9, null) == null);
        try std.testing.expect(selector_state.removeValueBinding(&sel, "kept"));
        try selector_state.bindValueLoc(&sel, "temporary", .{ .arg64 = .r9 });
        try tx.rollback();
        try std.testing.expect((try live(&sel, .r8, null)).?.ptr == original[0..].ptr);
        try std.testing.expect(sel.last_scalar_names[@backingInt(x86_64_types.ArgReg.r8)].?.ptr == original[0..].ptr);
        try std.testing.expect(try live(&sel, .r9, null) == null);
    }
}
