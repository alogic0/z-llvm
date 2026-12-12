const std = @import("std");
const common = @import("tool_common.zig");

/// Standalone checks use the managed command's workspace when one is present.
/// Never delete an existing failed attempt to make room for a new one.
pub fn initTemp(init: std.process.Init, prefix: []const u8) !common.TempDir {
    const root = init.environ_map.get("ZLLVM_TEMP_ROOT") orelse "tmp";
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(init.io, root);
    const path = try std.fmt.allocPrint(init.gpa, "{s}/{s}-{d}-{d}", .{
        root, prefix, std.os.linux.getpid(), std.Io.Clock.awake.now(init.io).nanoseconds,
    });
    errdefer init.gpa.free(path);
    try cwd.createDir(init.io, path, .default_dir);
    return .{ .path = path };
}
