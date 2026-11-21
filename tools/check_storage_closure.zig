const std = @import("std");
const closure = @import("validation/storage_closure.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) {
        try std.Io.File.stderr().writeStreamingAll(init.io, "usage: check-storage-closure PROJECT_ROOT STORAGE_JSON OWNER_DIR\n");
        return error.InvalidArguments;
    }
    const verified = try closure.verify(init.gpa, init.io, args[1], args[2], args[3]);
    defer init.gpa.free(verified);
    try std.Io.File.stdout().writeStreamingAll(init.io, verified);
}
