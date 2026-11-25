const std = @import("std");
const ir = @import("core.zig");
const identifiers = @import("identifiers.zig");

pub const Equality = enum { spelling, decoded };

/// Borrows an immutable definition table for one legalization pass. Query
/// spellings are copied because callers may pass slices of temporary text.
pub const Cache = struct {
    allocator: std.mem.Allocator,
    definitions: []const ir.NamedTypeDefinition,
    equality: Equality,
    entries: std.StringHashMapUnmanaged(?[]const u8) = .empty,

    pub fn deinit(cache: *Cache) void {
        var keys = cache.entries.keyIterator();
        while (keys.next()) |key| cache.allocator.free(key.*);
        cache.entries.deinit(cache.allocator);
    }

    fn remember(cache: *Cache, spelling: []const u8, result: ?[]const u8) void {
        cache.entries.ensureUnusedCapacity(cache.allocator, 1) catch return;
        const key = cache.allocator.dupe(u8, spelling) catch return;
        cache.entries.putAssumeCapacityNoClobber(key, result);
    }
};

pub fn body(definitions: []const ir.NamedTypeDefinition, equality: Equality, name: []const u8, cache: ?*Cache) ?[]const u8 {
    if (cache) |memo| {
        if (memo.definitions.ptr == definitions.ptr and memo.definitions.len == definitions.len and memo.equality == equality) {
            if (memo.entries.getPtr(name)) |entry| return entry.*;
            const result = scan(definitions, equality, name);
            memo.remember(name, result);
            return result;
        }
    }
    return scan(definitions, equality, name);
}

fn scan(definitions: []const ir.NamedTypeDefinition, equality: Equality, name: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (definitions) |named| {
        const matches = switch (equality) {
            .spelling => std.mem.eql(u8, named.name, name),
            .decoded => identifiers.eql(named.name, name),
        };
        if (matches) {
            if (found != null) return null;
            found = named.body;
        }
    }
    return found;
}

test "named type lookup retains raw spellings and both negative outcomes" {
    const defs = [_]ir.NamedTypeDefinition{
        .{ .name = "Foo", .body = "i8", .raw = "" },
        .{ .name = "7", .body = "i16", .raw = "" },
        .{ .name = "\"7\"", .body = "i32", .raw = "" },
        .{ .name = "Dup", .body = "i64", .raw = "" },
        .{ .name = "\"\\44up\"", .body = "i1", .raw = "" },
        .{ .name = "\"bad\\q\"", .body = "ptr", .raw = "" },
    };
    var cache = Cache{ .allocator = std.testing.allocator, .definitions = &defs, .equality = .decoded };
    defer cache.deinit();
    var query = [_]u8{ 'F', 'o', 'o' };
    try std.testing.expectEqualStrings("i8", body(&defs, .decoded, &query, &cache).?);
    @memcpy(&query, "Dup");
    try std.testing.expect(body(&defs, .decoded, &query, &cache) == null);
    try std.testing.expect(body(&defs, .decoded, "Absent", &cache) == null);
    try std.testing.expect(cache.entries.getPtr("Dup").?.* == null);
    try std.testing.expect(cache.entries.getPtr("Absent").?.* == null);
    try std.testing.expectEqualStrings("i8", cache.entries.getPtr("Foo").?.*.?);
    try std.testing.expectEqualStrings("i8", body(&defs, .decoded, "\"\\46oo\"", &cache).?);
    try std.testing.expectEqualStrings("i16", body(&defs, .decoded, "007", &cache).?);
    try std.testing.expectEqualStrings("i32", body(&defs, .decoded, "\"\\37\"", &cache).?);
    try std.testing.expect(body(&defs, .decoded, "\"bad\\q\"", &cache) == null);
    // A different mode or slice must use its own lookup semantics.
    try std.testing.expectEqualStrings("ptr", body(&defs, .spelling, "\"bad\\q\"", &cache).?);
    try std.testing.expectEqualStrings("i64", body(defs[0..4], .decoded, "Dup", &cache).?);
    const other = [_]ir.NamedTypeDefinition{.{ .name = "Foo", .body = "i1", .raw = "" }};
    try std.testing.expectEqualStrings("i1", body(&other, .decoded, "Foo", &cache).?);
}

test "named type lookup preserves the scan result on table or key allocation failure" {
    const defs = [_]ir.NamedTypeDefinition{.{ .name = "T", .body = "i32", .raw = "" }};
    for ([_]usize{ 0, 1 }) |failure| {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = failure });
        var cache = Cache{ .allocator = failing.allocator(), .definitions = &defs, .equality = .decoded };
        defer cache.deinit();
        try std.testing.expectEqualStrings("i32", body(&defs, .decoded, "T", &cache).?);
        try std.testing.expect(failing.has_induced_failure);
        try std.testing.expectEqual(@as(u32, 0), cache.entries.count());
        try std.testing.expect(body(&defs, .decoded, "Missing", &cache) == null);
    }
}
