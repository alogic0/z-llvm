//! Shared preparation and selection contracts for textual IR and frontend
//! adapters. Callers choose optimization explicitly; diagnostics have their own
//! writer so object bytes never contain pass traces or timing reports.
const std = @import("std");
const ir = @import("ir.zig");
const pm = @import("pass_manager.zig");
const pipelines = @import("pipelines.zig");
const codegen = @import("codegen.zig");
const profiling = @import("compilation_profile.zig");

pub const Options = struct {
    optimization: ?[]const u8 = null,
    passes: pm.RunOptions = .{},
    profile: ?*profiling.Profile = null,
};
pub const SelectionOptions = codegen.x86_64.CodegenOptions;

/// Validate a deferred request without constructing or optimizing a module.
pub fn validate(allocator: std.mem.Allocator, options: Options) !void {
    const sequence = options.optimization orelse return;
    var manager = pm.ModulePassManager.init(allocator);
    defer manager.deinit();
    try pipelines.addPasses(&manager, sequence);
}

pub fn prepare(allocator: std.mem.Allocator, io: ?std.Io, module: *ir.Module, diagnostics: *std.Io.Writer, options: Options) !void {
    {
        const scope = profiling.enter(options.profile, .verify);
        defer scope.end();
        try module.verify();
    }
    const sequence = options.optimization orelse return;
    const scope = profiling.enter(options.profile, .optimize);
    defer scope.end();
    var manager = pm.ModulePassManager.init(allocator);
    defer manager.deinit();
    try pipelines.addPasses(&manager, sequence);
    // Entry and every surviving pass already verify this module. Keep the
    // requested sequence intact when individual pass slots are observable.
    if (options.passes.verify_each_pass and !options.passes.trace and !options.passes.timing and options.passes.pass_limit == null) {
        var retained: usize = 0;
        for (manager.passes.items) |pass| {
            if (pass.category == .mandatory and pass.run == @import("passes/verify.zig").pass.run) continue;
            manager.passes.items[retained] = pass;
            retained += 1;
        }
        manager.passes.shrinkRetainingCapacity(retained);
    }
    var context: pm.Context = .{ .allocator = allocator, .io = io };
    _ = try manager.runWithOptions(module, &context, diagnostics, options.passes);
}

pub fn select(allocator: std.mem.Allocator, triple: []const u8, function: ir.Function, options: SelectionOptions) !codegen.x86_64.MachineFunction {
    return codegen.x86_64.lowerFunctionWithOptions(allocator, triple, function, options);
}
