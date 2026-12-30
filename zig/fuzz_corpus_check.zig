//! Fails when `zig/fuzz_corpus/` contains a binary file, a directory, a
//! symlink, or a name ending in `.bin` or `.gz` in any letter case.
//! Run from the repository root.
const std = @import("std");
const corpus = @import("fuzz_corpus.zig");

/// Check `zig/fuzz_corpus/` and exit 1 when an entry is refused.
/// An absent directory passes.
pub fn main(init: std.process.Init) !void {
    _ = corpus.checkDir(init.gpa, init.io, "zig/fuzz_corpus", true) catch |err| {
        std.debug.print("fuzz corpus check failed: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}
