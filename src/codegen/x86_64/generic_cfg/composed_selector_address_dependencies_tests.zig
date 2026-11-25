const std = @import("std");
const x86_64_machine = @import("../machine.zig");
const address_dependencies = @import("composed_selector_address_dependencies.zig");
const state_data = @import("composed_selector_state_data.zig");
const selector_state = @import("composed_selector_state.zig");
const stage2_planning = @import("stage2_planning.zig");

const AddressDependencyDomain = address_dependencies.AddressDependencyDomain;
const ComposedBlockSelector = state_data.ComposedBlockSelector;
const MachineFunction = x86_64_machine.MachineFunction;
const SelectorAllocationPlan = stage2_planning.SelectorAllocationPlan;

test "generic cfg selector physical lookups preserve dependency errors on unrelated spill homes" {
    var machine = MachineFunction.init("physical-lookup-errors", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector_state.beginPhysicalBindingFacts(&selector);
    try selector_state.bindValueLoc(&selector, "unrelated", .{ .spill64 = .slot0 });
    try std.testing.expect(try selector_state.liveAccumulatorName(&selector) == null);
    try std.testing.expect(try selector_state.liveAccumulatorNameAfterCurrent(&selector) == null);
    try std.testing.expect(try selector_state.liveAccumulatorNameExcept(&selector, "ignored") == null);
    try std.testing.expect(try selector_state.liveEaxName(&selector) == null);
    try std.testing.expect(try selector_state.liveRaxName(&selector) == null);
    try std.testing.expect(try selector_state.liveScalarNameInRegExcept(&selector, .r8, null) == null);
    try std.testing.expect(try selector_state.livePairNameContainingRegExcept(&selector, .r8, null) == null);
    try selector.address_dependencies.replaceAddress("owner", &.{
        .{ .name = "dependency", .identity_type = .integer, .role = .index },
    });
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveAccumulatorName(&selector));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveAccumulatorNameAfterCurrent(&selector));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveAccumulatorNameExcept(&selector, "ignored"));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveEaxName(&selector));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveRaxName(&selector));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.liveScalarNameInRegExcept(&selector, .r8, null));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.livePairNameContainingRegExcept(&selector, .r8, null));
}

test "generic cfg selector physical lookup filters preserve width aliasing and liveness boundaries" {
    var machine = MachineFunction.init("physical-lookup-boundaries", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 5;
    try selector_state.bindValueLoc(&selector, "unrelated", .{ .spill64 = .slot0 });
    try selector_state.bindValueLoc(&selector, "accumulator", .eax);
    try plan.interval_ends.put("accumulator", 5);
    try std.testing.expectEqualStrings("accumulator", (try selector_state.liveAccumulatorName(&selector)).?);
    try std.testing.expect(try selector_state.liveAccumulatorNameAfterCurrent(&selector) == null);
    try std.testing.expect(try selector_state.liveEaxName(&selector) == null);
    try plan.interval_ends.put("accumulator", 6);
    try std.testing.expectEqualStrings("accumulator", (try selector_state.liveEaxName(&selector)).?);
    try std.testing.expect(try selector_state.liveRaxName(&selector) == null);
    try std.testing.expect(try selector_state.liveAccumulatorNameExcept(&selector, "accumulator") == null);
    try selector_state.bindValueLoc(&selector, "accumulator", .rax);
    try std.testing.expect(try selector_state.liveEaxName(&selector) == null);
    try std.testing.expectEqualStrings("accumulator", (try selector_state.liveRaxName(&selector)).?);
    try selector_state.bindValueLoc(&selector, "scalar", .{ .scratch32 = .r8 });
    try plan.interval_ends.put("scalar", 6);
    try std.testing.expectEqualStrings("scalar", (try selector_state.liveScalarNameInRegExcept(&selector, .r8, null)).?);
    try std.testing.expect(try selector_state.liveScalarNameInRegExcept(&selector, .r8, "scalar") == null);
    try std.testing.expect(try selector_state.livePairNameContainingRegExcept(&selector, .r8, null) == null);
    try selector_state.bindValueLoc(&selector, "pair", .{ .scratch128 = .{ .lo = .r9, .hi = .rdi } });
    try plan.interval_ends.put("pair", 6);
    try std.testing.expectEqualStrings("pair", (try selector_state.livePairNameContainingRegExcept(&selector, .rdi, null)).?);
    try std.testing.expect(try selector_state.livePairNameContainingRegExcept(&selector, .rdi, "pair") == null);
    try std.testing.expect(try selector_state.liveScalarNameInRegExcept(&selector, .rdi, null) == null);
}

const TypedIdentity = struct {
    name: []const u8,
    identity_type: AddressDependencyDomain.IdentityType,
};

const TestLiveness = struct {
    live_owners: []const []const u8,
    identities: []const TypedIdentity,

    pub fn validateOwner(context: TestLiveness, owner: AddressDependencyDomain.OwnerView) !void {
        try context.requireIdentity(owner.name, owner.identity_type);
    }

    pub fn isOwnerLive(context: TestLiveness, owner_name: []const u8) !bool {
        for (context.live_owners) |live_name| {
            if (std.mem.eql(u8, live_name, owner_name)) return true;
        }
        return false;
    }

    pub fn validateDependency(context: TestLiveness, dependency: AddressDependencyDomain.DependencyView) !void {
        try context.requireIdentity(dependency.name, dependency.identity_type);
    }

    fn requireIdentity(context: TestLiveness, name: []const u8, identity_type: AddressDependencyDomain.IdentityType) !void {
        for (context.identities) |identity| {
            if (!std.mem.eql(u8, identity.name, name)) continue;
            if (identity.identity_type != identity_type) return error.TestIdentityTypeMismatch;
            return;
        }
        return error.TestMissingIdentity;
    }
};

test "generic cfg selector address dependency domain extends base index addend and transitive liveness in owner direction" {
    var domain: AddressDependencyDomain = .{};
    try domain.replaceAddress("derived", &.{
        .{ .name = "base-address", .identity_type = .address, .role = .base },
        .{ .name = "index", .identity_type = .integer, .role = .index },
        .{ .name = "addend", .identity_type = .integer, .role = .addend },
    });
    try domain.replaceAddress("base-address", &.{
        .{ .name = "root-pointer", .identity_type = .pointer, .role = .base },
    });
    const identities = [_]TypedIdentity{
        .{ .name = "derived", .identity_type = .address },
        .{ .name = "base-address", .identity_type = .address },
        .{ .name = "index", .identity_type = .integer },
        .{ .name = "addend", .identity_type = .integer },
        .{ .name = "root-pointer", .identity_type = .pointer },
    };
    const live = [_][]const u8{"derived"};
    const context = TestLiveness{ .live_owners = &live, .identities = &identities };

    try std.testing.expect(try domain.dependencyIsRequired("base-address", context));
    try std.testing.expect(try domain.dependencyIsRequired("index", context));
    try std.testing.expect(try domain.dependencyIsRequired("addend", context));
    try std.testing.expect(try domain.dependencyIsRequired("root-pointer", context));
    try std.testing.expect(!try domain.dependencyIsRequired("derived", context));
}

test "generic cfg selector address dependency domain fails closed for missing identities cycles and invalid roles" {
    var missing: AddressDependencyDomain = .{};
    try missing.replaceAddress("owner", &.{
        .{ .name = "missing", .identity_type = .integer, .role = .index },
    });
    const owner_only = [_]TypedIdentity{
        .{ .name = "owner", .identity_type = .address },
    };
    const live = [_][]const u8{"owner"};
    try std.testing.expectError(error.TestMissingIdentity, missing.dependencyIsRequired(
        "missing",
        TestLiveness{ .live_owners = &live, .identities = &owner_only },
    ));

    var cyclic: AddressDependencyDomain = .{};
    try cyclic.replaceAddress("first", &.{
        .{ .name = "second", .identity_type = .address, .role = .base },
    });
    const before_cycle = cyclic;
    try std.testing.expectError(error.AddressDependencyCycle, cyclic.replaceAddress("second", &.{
        .{ .name = "first", .identity_type = .address, .role = .base },
    }));
    try std.testing.expect(cyclic.eql(&before_cycle));

    var invalid: AddressDependencyDomain = .{};
    try std.testing.expectError(error.AddressDependencyInvalidRoleType, invalid.replaceAddress("bad", &.{
        .{ .name = "integer-base", .identity_type = .integer, .role = .base },
    }));
}

test "generic cfg selector address dependency domain releases dead owners and separates shared dependencies" {
    var domain: AddressDependencyDomain = .{};
    try domain.replaceAddress("first", &.{
        .{ .name = "shared", .identity_type = .integer, .role = .index },
    });
    try domain.replaceAddress("second", &.{
        .{ .name = "shared", .identity_type = .integer, .role = .index },
    });
    const identities = [_]TypedIdentity{
        .{ .name = "first", .identity_type = .address },
        .{ .name = "second", .identity_type = .address },
        .{ .name = "shared", .identity_type = .integer },
    };
    const both_live = [_][]const u8{ "first", "second" };
    try std.testing.expect(try domain.dependencyIsRequired(
        "shared",
        TestLiveness{ .live_owners = &both_live, .identities = &identities },
    ));

    domain.removeOwner("first");
    const second_live = [_][]const u8{"second"};
    try std.testing.expect(try domain.dependencyIsRequired(
        "shared",
        TestLiveness{ .live_owners = &second_live, .identities = &identities },
    ));

    const none_live = [_][]const u8{};
    try std.testing.expect(!try domain.dependencyIsRequired(
        "shared",
        TestLiveness{ .live_owners = &none_live, .identities = &identities },
    ));
    domain.removeOwner("second");
    try std.testing.expectEqual(@as(usize, 0), domain.count());
}

test "generic cfg selector address owner removal accepts borrowed identities and preserves independent copies" {
    for ([_]bool{ false, true }) |empty_replacement| {
        var domain: AddressDependencyDomain = .{};
        for ([_][]const u8{ "first", "middle", "last" }) |name| {
            try domain.replaceAddress(name, &.{
                .{ .name = "shared-index", .identity_type = .integer, .role = .index },
            });
        }
        const before = domain;
        const borrowed_name = domain.ownerAt(1).?.name;
        if (empty_replacement) {
            try domain.replaceAddress(borrowed_name, &.{});
        } else {
            domain.removeOwner(borrowed_name);
        }
        try domain.validate();
        try std.testing.expectEqual(@as(usize, 2), domain.count());
        try std.testing.expectEqualStrings("first", domain.ownerAt(0).?.name);
        try std.testing.expectEqualStrings("last", domain.ownerAt(1).?.name);
        try std.testing.expectEqualStrings("middle", before.ownerAt(1).?.name);
        try std.testing.expectEqual(@as(usize, 3), before.count());

        const after = domain;
        domain.removeOwner("missing");
        try std.testing.expect(domain.eql(&after));
        try domain.replaceAddress("missing", &.{});
        try std.testing.expect(domain.eql(&after));
        domain.removeOwner(domain.ownerAt(0).?.name);
        domain.removeOwner(domain.ownerAt(0).?.name);
        domain.removeOwner("missing");
        try std.testing.expectEqual(@as(usize, 0), domain.count());
        try std.testing.expectEqual(@as(usize, 3), before.count());
    }
}

test "generic cfg selector address dependency domain rebind and failed replacement are atomic" {
    var domain: AddressDependencyDomain = .{};
    try domain.replaceAddress("owner", &.{
        .{ .name = "old-index", .identity_type = .integer, .role = .index },
    });
    try domain.replaceAddress("owner", &.{
        .{ .name = "new-index", .identity_type = .integer, .role = .index },
    });
    const identities = [_]TypedIdentity{
        .{ .name = "owner", .identity_type = .address },
        .{ .name = "old-index", .identity_type = .integer },
        .{ .name = "new-index", .identity_type = .integer },
    };
    const live = [_][]const u8{"owner"};
    const context = TestLiveness{ .live_owners = &live, .identities = &identities };
    try std.testing.expect(!try domain.dependencyIsRequired("old-index", context));
    try std.testing.expect(try domain.dependencyIsRequired("new-index", context));

    const before_failure = domain;
    try std.testing.expectError(error.AddressDependencyDuplicateRole, domain.replaceAddress("owner", &.{
        .{ .name = "one", .identity_type = .integer, .role = .index },
        .{ .name = "two", .identity_type = .integer, .role = .index },
    }));
    try std.testing.expect(domain.eql(&before_failure));
}

test "generic cfg selector address dependency domain fixed capacity and stable inline identity lifetime fail closed" {
    var domain: AddressDependencyDomain = .{};
    var owner_buffer = [_]u8{ 'o', 'w', 'n', 'e', 'r' };
    var dependency_buffer = [_]u8{ 'i', 'n', 'd', 'e', 'x' };
    try domain.replaceAddress(&owner_buffer, &.{
        .{ .name = &dependency_buffer, .identity_type = .integer, .role = .index },
    });
    @memset(&owner_buffer, 'x');
    @memset(&dependency_buffer, 'y');
    const stable = domain.ownerNamed("owner").?;
    try std.testing.expectEqualStrings("owner", stable.name);
    try std.testing.expectEqualStrings("index", stable.dependencySlice()[0].name);

    var full: AddressDependencyDomain = .{};
    var name_buffer: [32]u8 = undefined;
    for (0..AddressDependencyDomain.max_owners) |index| {
        const name = try std.fmt.bufPrint(&name_buffer, "owner-{d}", .{index});
        try full.replaceAddress(name, &.{
            .{ .name = "shared", .identity_type = .integer, .role = .index },
        });
    }
    const before_overflow = full;
    try std.testing.expectError(error.AddressDependencyDomainCapacityExceeded, full.replaceAddress("overflow", &.{
        .{ .name = "shared", .identity_type = .integer, .role = .index },
    }));
    try std.testing.expect(full.eql(&before_overflow));
}

test "generic cfg selector address dependency authority migrates stack pointer liveness and rolls back exactly" {
    var machine = MachineFunction.init("address-dependency-state", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("index", 1);
    try plan.interval_ends.put("addend", 1);
    try plan.interval_ends.put("pointer", 10);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 5;
    try selector_state.bindValueLoc(&selector, "index", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&selector, "addend", .{ .scratch64 = .r9 });
    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index", .addend_name = "addend" },
    } });
    try std.testing.expect(try selector_state.valueIsLiveAfterCurrent(&selector, "index"));
    try std.testing.expect(try selector_state.valueIsLiveAfterCurrent(&selector, "addend"));

    const saved_domain = selector.address_dependencies;
    var transaction = try selector_state.AccumulatorDefinitionTransaction.begin(&selector);
    _ = selector_state.removeValueBinding(&selector, "pointer");
    try std.testing.expectEqual(@as(usize, 0), selector.address_dependencies.count());
    try transaction.rollback();
    try std.testing.expect(selector.address_dependencies.eql(&saved_domain));
    try std.testing.expect(selector_state.valueLoc(&selector, "pointer") != null);
    transaction.deinit();

    _ = selector_state.removeValueBinding(&selector, "pointer");
    try std.testing.expect(!try selector_state.valueIsLiveAfterCurrent(&selector, "index"));
}

test "generic cfg selector address dependency liveness fails closed for missing binding plan entry and stale edge" {
    var machine = MachineFunction.init("address-dependency-malformed", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("index", 1);
    try plan.interval_ends.put("pointer", 10);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 5;
    try selector_state.bindValueLoc(&selector, "index", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index" },
    } });

    const index_binding = selector.values.get("index").?;
    _ = selector.values.remove("index");
    try std.testing.expectError(error.AddressDependencyMissingBinding, selector_state.valueIsLiveAfterCurrent(&selector, "index"));
    try selector.values.put("index", index_binding);

    _ = plan.interval_ends.remove("index");
    try std.testing.expectError(error.AddressDependencyMissingPlanEntry, selector_state.valueIsLiveAfterCurrent(&selector, "index"));
    try plan.interval_ends.put("index", 1);

    const pointer_binding = selector.values.get("pointer").?;
    _ = selector.values.remove("pointer");
    try std.testing.expectError(error.AddressDependencyMissingOwnerBinding, selector_state.valueIsLiveAfterCurrent(&selector, "index"));
    try selector.values.put("pointer", pointer_binding);

    try selector.values.put("pointer", .{ .vreg = pointer_binding.vreg, .loc = .{ .stack_i32_ptr = .{ .disp = 4 } } });
    try std.testing.expectError(error.AddressDependencyStaleEdge, selector_state.valueIsLiveAfterCurrent(&selector, "index"));
}

test "generic cfg selector address dependency liveness distinguishes missing plan owner entry and legacy empty domain" {
    var machine = MachineFunction.init("address-dependency-missing-plan", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    try std.testing.expect(!try selector_state.valueIsLiveAfterCurrent(&selector, "ordinary"));

    try selector.address_dependencies.replaceAddress("pointer", &.{
        .{ .name = "index", .identity_type = .integer, .role = .index },
    });
    try std.testing.expectError(
        error.AddressDependencyMissingPlan,
        selector_state.valueIsLiveAfterCurrent(&selector, "index"),
    );

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("index", 1);
    selector.allocation_plan = &plan;
    selector.current_position = 5;
    try selector_state.bindValueLoc(&selector, "index", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index" },
    } });
    try std.testing.expectError(
        error.AddressDependencyMissingOwnerPlanEntry,
        selector_state.valueIsLiveAfterCurrent(&selector, "index"),
    );
}

test "generic cfg selector unified liveness boundary includes dependencies whose owner ends at current" {
    var machine = MachineFunction.init("address-dependency-boundary", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);
    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("index", 1);
    try plan.interval_ends.put("pointer", 5);

    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector.allocation_plan = &plan;
    selector.current_position = 5;
    try selector_state.bindValueLoc(&selector, "index", .{ .scratch64 = .r8 });
    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index" },
    } });

    try std.testing.expect(!try selector_state.valueIsLiveAfterCurrent(&selector, "index"));
    try std.testing.expect(try selector_state.valueIsLiveAtOrAfterCurrent(&selector, "index"));
}

test "generic cfg selector empty dependency queries keep interval boundaries and revalidate a later graph" {
    var machine = MachineFunction.init("empty-dependency-boundary", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    try std.testing.expect(!try selector_state.valueIsLiveAfterCurrent(&selector, "ordinary"));
    try std.testing.expect(!try selector_state.valueIsLiveAtOrAfterCurrent(&selector, "ordinary"));

    var plan = SelectorAllocationPlan.init(std.testing.allocator);
    defer plan.deinit();
    try plan.interval_ends.put("ordinary", 5);
    selector.allocation_plan = &plan;
    selector.current_position = 5;
    try std.testing.expect(!try selector_state.valueIsLiveAfterCurrent(&selector, "ordinary"));
    try std.testing.expect(try selector_state.valueIsLiveAtOrAfterCurrent(&selector, "ordinary"));
    try std.testing.expect(try selector_state.valueIsLiveAfterCurrent(&selector, "unbounded"));
    try std.testing.expect(try selector_state.valueIsLiveAtOrAfterCurrent(&selector, "unbounded"));

    try selector.address_dependencies.replaceAddress("pointer", &.{
        .{ .name = "ordinary", .identity_type = .integer, .role = .index },
    });
    try std.testing.expectError(error.AddressDependencyMissingOwnerPlanEntry, selector_state.valueIsLiveAfterCurrent(&selector, "ordinary"));
    try std.testing.expectError(error.AddressDependencyMissingOwnerPlanEntry, selector_state.valueIsLiveAtOrAfterCurrent(&selector, "ordinary"));
    selector.allocation_plan = null;
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.valueIsLiveAfterCurrent(&selector, "ordinary"));
    try std.testing.expectError(error.AddressDependencyMissingPlan, selector_state.valueIsLiveAtOrAfterCurrent(&selector, "ordinary"));
}

test "generic cfg selector address dependencies remain transitive through the at-or-after boundary" {
    var domain: AddressDependencyDomain = .{};
    try domain.replaceAddress("outer", &.{
        .{ .name = "inner", .identity_type = .address, .role = .base },
    });
    try domain.replaceAddress("inner", &.{
        .{ .name = "root", .identity_type = .pointer, .role = .base },
    });
    const identities = [_]TypedIdentity{
        .{ .name = "outer", .identity_type = .address },
        .{ .name = "inner", .identity_type = .address },
        .{ .name = "root", .identity_type = .pointer },
    };
    const after_live = [_][]const u8{};
    try std.testing.expect(!try domain.dependencyIsRequired(
        "root",
        TestLiveness{ .live_owners = &after_live, .identities = &identities },
    ));
    const at_or_after_live = [_][]const u8{"outer"};
    try std.testing.expect(try domain.dependencyIsRequired(
        "root",
        TestLiveness{ .live_owners = &at_or_after_live, .identities = &identities },
    ));
}

test "generic cfg selector malformed dependency plans propagate through preservation callers" {
    var machine = MachineFunction.init("address-dependency-preservation-errors", .{ .int = 32 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    try selector_state.bindValueLoc(&selector, "ignored", .eax);
    try selector_state.bindValueLoc(&selector, "alias", .rax);
    try selector.address_dependencies.replaceAddress("owner", &.{
        .{ .name = "dependency", .identity_type = .integer, .role = .index },
    });

    selector.preserve_current_position_values = true;
    try std.testing.expectError(
        error.AddressDependencyMissingPlan,
        selector_state.valueMustSurviveClobber(&selector, "alias"),
    );
    try std.testing.expectError(
        error.AddressDependencyMissingPlan,
        selector_state.liveAccumulatorName(&selector),
    );
    try std.testing.expectError(
        error.AddressDependencyMissingPlan,
        selector_state.liveAccumulatorNameExcept(&selector, "ignored"),
    );
}

test "generic cfg selector dependency publication preserves binding facts and deferred rollback" {
    var machine = MachineFunction.init("dependency-publication", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    selector_state.beginPhysicalBindingFacts(&selector);
    selector.value_snapshot = .ready;
    try selector_state.bindValueLoc(&selector, "saved", .rax);
    try selector.values.ensureUnusedCapacity(2);
    const facts = selector.physical_binding_facts;
    const ValueTransaction = @import("composed_selector_value_use_transaction.zig").ValueUseTransaction;
    var transaction = try ValueTransaction.begin(&selector);
    defer transaction.deinit();

    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{ .disp = 4 } });
    try std.testing.expect(selector.value_snapshot == .pending);
    try std.testing.expectEqual(@as(usize, 0), selector.address_dependencies.count());
    try selector_state.bindValueLoc(&selector, "pointer", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index", .addend_name = "addend" },
    } });
    try std.testing.expect(selector.value_snapshot == .ready);
    const owner = selector.address_dependencies.ownerNamed("pointer").?;
    try std.testing.expectEqual(@as(usize, 2), owner.dependencySlice().len);
    try std.testing.expectEqualStrings("index", owner.dependencySlice()[0].name);
    try std.testing.expectEqualStrings("addend", owner.dependencySlice()[1].name);
    try selector_state.bindValueLoc(&selector, "pointer", .{ .scratch64 = .r9 });
    try std.testing.expectEqual(@as(usize, 0), selector.address_dependencies.count());
    try std.testing.expect(!selector.physical_binding_facts.scalarEmpty(.r9));
    try std.testing.expect(selector_state.removeValueBinding(&selector, "saved"));
    try std.testing.expect(selector.physical_binding_facts.accumulatorEmpty());
    try transaction.rollback();
    try std.testing.expect(selector.values.get("saved").?.loc == .rax);
    try std.testing.expect(!selector.values.contains("pointer"));
    try std.testing.expectEqualDeep(facts, selector.physical_binding_facts);
    try std.testing.expectEqual(@as(usize, 0), selector.address_dependencies.count());
}

test "generic cfg selector dependency removal accepts a borrowed orphan owner" {
    var machine = MachineFunction.init("dependency-orphan", .{ .int = 64 });
    defer machine.deinit(std.testing.allocator);
    var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
    defer selector.deinit();
    for ([_][]const u8{ "first", "orphan", "last" }) |name| {
        try selector.address_dependencies.replaceAddress(name, &.{
            .{ .name = "index", .identity_type = .integer, .role = .index },
        });
    }
    const borrowed = selector.address_dependencies.ownerAt(1).?.name;
    try std.testing.expect(!selector_state.removeValueBinding(&selector, borrowed));
    try std.testing.expectEqual(@as(usize, 2), selector.address_dependencies.count());
    try std.testing.expectEqualStrings("first", selector.address_dependencies.ownerAt(0).?.name);
    try std.testing.expectEqualStrings("last", selector.address_dependencies.ownerAt(1).?.name);
    try selector.address_dependencies.validate();
}

test "generic cfg selector dependency validation precedes snapshot materialization and fallible reserve" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    const allocator = failing.allocator();
    var machine = MachineFunction.init("dependency-reserve", .{ .int = 64 });
    defer machine.deinit(allocator);
    var selector = ComposedBlockSelector.init(allocator, &machine);
    defer selector.deinit();
    selector_state.beginPhysicalBindingFacts(&selector);
    selector.value_snapshot = .ready;
    try selector_state.bindValueLoc(&selector, "root", .rax);
    try selector_state.bindValueLoc(&selector, "kept", .{ .stack_i32_ptr = .{
        .disp = 8,
        .index = .{ .reg = .r9, .name = "index" },
    } });
    var keys: [32][8]u8 = undefined;
    var i: usize = 0;
    while (selector.values.unmanaged.available != 0) : (i += 1) {
        const name = try std.fmt.bufPrint(&keys[i], "{d}", .{i});
        try selector_state.bindValueLoc(&selector, name, .{ .spill64 = .slot0 });
    }

    const domain = selector.address_dependencies;
    const facts = selector.physical_binding_facts;
    const count = selector.values.count();
    var tx = try selector_state.AccumulatorDefinitionTransaction.begin(&selector);
    defer tx.deinit();
    failing.fail_index = failing.alloc_index;
    try std.testing.expectError(error.AddressDependencyCycle, selector_state.bindValueLoc(&selector, "root", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "root" },
    } }));
    try std.testing.expect(selector.value_snapshot == .pending);
    try std.testing.expectError(error.OutOfMemory, selector_state.bindValueLoc(&selector, "root", .{ .stack_i32_ptr = .{
        .disp = 4,
        .index = .{ .reg = .r8, .name = "index", .addend_name = "addend" },
    } }));
    try std.testing.expect(selector.value_snapshot == .ready);
    try std.testing.expectEqual(count, selector.values.count());
    try std.testing.expect(selector.values.get("root").?.loc == .rax);
    try std.testing.expect(selector.address_dependencies.eql(&domain));
    try std.testing.expectEqualDeep(facts, selector.physical_binding_facts);
    failing.fail_index = std.math.maxInt(usize);
    try tx.rollback();
    try std.testing.expect(selector.address_dependencies.eql(&domain));
}

test "dependency snapshot owns active records and restores longer and shorter domains" {
    var original: AddressDependencyDomain = .{};
    const empty = original.snapshot();
    const dependencies = [_]AddressDependencyDomain.DependencySpec{
        .{ .name = "base", .identity_type = .pointer, .role = .base },
        .{ .name = "offset", .identity_type = .integer, .role = .index },
        .{ .name = "extra", .identity_type = .integer, .role = .addend },
    };
    var bytes: [24]u8 = undefined;
    for (0..AddressDependencyDomain.max_owners) |index| {
        const name = try std.fmt.bufPrint(&bytes, "owner-{d}", .{index});
        try original.replaceAddress(name, &dependencies);
    }
    const full = original.snapshot();
    try std.testing.expect(full.eql(&original));
    const saved = full.ownerAt(0).?;
    const live = original.ownerAt(0).?;
    try std.testing.expect(saved.name.ptr != live.name.ptr);
    for (saved.dependencySlice(), live.dependencySlice()) |lhs, rhs| {
        try std.testing.expect(lhs.name.ptr != rhs.name.ptr);
    }
    original.removeOwner(live.name);
    try std.testing.expectEqualStrings("owner-0", saved.name);
    try std.testing.expectEqualStrings("owner-1", original.ownerAt(0).?.name);
    const partial = original.snapshot();
    full.copyTo(&original);
    try std.testing.expect(full.eql(&original));
    partial.copyTo(&original);
    try std.testing.expect(partial.eql(&original));
    try std.testing.expect(original.ownerAt(AddressDependencyDomain.max_owners - 1) == null);
    empty.copyTo(&original);
    try std.testing.expect(original.ownerAt(0) == null);
    try original.validate();
}

test "dependency snapshots nest across value and accumulator transactions" {
    const ValueTransaction = @import("composed_selector_value_use_transaction.zig").ValueUseTransaction;
    const AccumulatorTransaction = selector_state.AccumulatorDefinitionTransaction;
    const dep = [_]AddressDependencyDomain.DependencySpec{.{ .name = "index", .identity_type = .integer, .role = .index }};
    inline for (.{ .{ ValueTransaction, AccumulatorTransaction }, .{ AccumulatorTransaction, ValueTransaction } }) |owners| {
        var machine = MachineFunction.init("rollback-dependencies", .{ .int = 32 });
        defer machine.deinit(std.testing.allocator);
        var selector = ComposedBlockSelector.init(std.testing.allocator, &machine);
        defer selector.deinit();
        try selector.address_dependencies.replaceAddress("saved", &dep);
        var outer = try owners[0].begin(&selector);
        defer outer.deinit();
        selector.address_dependencies.removeOwner("saved");
        try selector.address_dependencies.replaceAddress("middle", &dep);
        var inner = try owners[1].begin(&selector);
        defer inner.deinit();
        selector.address_dependencies.removeOwner("middle");
        try inner.rollback();
        try std.testing.expectEqualStrings("middle", selector.address_dependencies.ownerAt(0).?.name);
        try selector.address_dependencies.replaceAddress("another", &dep);
        try outer.rollback();
        try std.testing.expectEqual(@as(usize, 1), selector.address_dependencies.count());
        try std.testing.expectEqualStrings("saved", selector.address_dependencies.ownerAt(0).?.name);
        try selector.address_dependencies.validate();
    }
}
