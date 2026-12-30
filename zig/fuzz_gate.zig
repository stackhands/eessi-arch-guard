//! Run a `zig build` fuzz command and fail when a fuzz input crashes.
//! Zig 0.17.1 prints that crash and still exits 0.
const std = @import("std");

const crash_markers = [_][]const u8{
    "input saved to",
    "failed with error.",
    "test process unexpectedly",
};

fn outputShowsCrash(text: []const u8) bool {
    for (crash_markers) |marker| {
        if (std.mem.indexOf(u8, text, marker) != null) return true;
    }
    return false;
}

fn writeAll(io: std.Io, file: std.Io.File, bytes: []const u8) !void {
    var buf: [4096]u8 = undefined;
    var out = file.writer(io, &buf);
    try out.interface.writeAll(bytes);
    try out.interface.flush();
}

/// Run the compiler command given in the remaining arguments.
/// The process fails when that command exits non-zero or its output names a fuzz crash.
pub fn main(init: std.process.Init) !void {
    var iter = std.process.Args.Iterator.init(init.minimal.args);
    _ = iter.next();
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(init.gpa);
    while (iter.next()) |arg| try argv.append(init.gpa, arg);
    if (argv.items.len == 0) return error.MissingCommand;

    const result = try std.process.run(init.gpa, init.io, .{ .argv = argv.items });
    defer init.gpa.free(result.stdout);
    defer init.gpa.free(result.stderr);
    try writeAll(init.io, .stdout(), result.stdout);
    try writeAll(init.io, .stderr(), result.stderr);
    if (!result.term.success() or outputShowsCrash(result.stderr) or outputShowsCrash(result.stdout)) {
        return error.FuzzCrash;
    }
}

test "fuzz crash markers fail the gate and a passing summary does not" {
    try std.testing.expect(outputShowsCrash("input saved to '.zig-cache/f/crash'\n"));
    try std.testing.expect(outputShowsCrash("failed with error.TestUnexpectedResult\n"));
    try std.testing.expect(outputShowsCrash("test process unexpectedly exited with code 1\n"));
    try std.testing.expect(!outputShowsCrash("failed command: ./test --listen=-\n"));
    try std.testing.expect(!outputShowsCrash("Build Summary: 5/5 steps succeeded; 197/199 tests passed\n"));
}
