//! The Zig build's --version starts with the version build.zig.zon declares
//! and ends with the commit given with -Dcommit.
//! A copy of the Zig source with another version is built with -Dcommit.
//! argv: build-version REPO ZIG

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 2) {
        std.debug.print("usage: build-version REPO [ZIG]\n", .{});
        return 2;
    }
    const repo = args[1];
    const zig = if (args.len > 2) args[2] else "zig";
    const tmp = init.environ_map.get("TMPDIR") orelse "/tmp";
    const work = try std.fmt.allocPrint(a, "{s}/eag-version.{d}", .{ tmp, linux.getpid() });
    try std.Io.Dir.cwd().createDirPath(init.io, work);
    try copyTree(a, init.io, try join(a, &.{ repo, "build.zig" }), try join(a, &.{ work, "build.zig" }));
    try copyTree(a, init.io, try join(a, &.{ repo, "build.zig.zon" }), try join(a, &.{ work, "build.zig.zon" }));
    try copyTree(a, init.io, try join(a, &.{ repo, "zig" }), try join(a, &.{ work, "zig" }));
    try copyTree(a, init.io, try join(a, &.{ repo, "tests" }), try join(a, &.{ work, "tests" }));
    const zon_path = try join(a, &.{ work, "build.zig.zon" });
    const zon = try std.Io.Dir.cwd().readFileAlloc(init.io, zon_path, a, .limited(1 << 20));
    const rewritten = try rewriteVersion(a, zon);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = zon_path, .data = rewritten });
    const out_dir = try join(a, &.{ work, "out" });
    const built = try std.process.run(a, init.io, .{
        .argv = &.{ zig, "build", "-Dcommit=0123abc", "--prefix", out_dir },
        .cwd = .{ .path = work },
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 20),
    });
    if (built.term != .exited or built.term.exited != 0) {
        std.debug.print("{s}", .{built.stderr});
        return 1;
    }
    const binary = try join(a, &.{ out_dir, "bin", "eessi-arch-guard" });
    const got_run = try std.process.run(a, init.io, .{
        .argv = &.{ binary, "--version" },
        .stdout_limit = .limited(1 << 16),
        .stderr_limit = .limited(1 << 16),
    });
    const got = std.mem.trimEnd(u8, got_run.stdout, "\n");
    if (std.mem.startsWith(u8, got, "0.0.0-check (") and std.mem.endsWith(u8, got, ", 0123abc)")) {
        std.debug.print("--version: {s}\n", .{got});
        return 0;
    }
    std.debug.print("--version '{s}' does not carry build.zig.zon's version and -Dcommit\n", .{got});
    return 1;
}

fn join(a: Allocator, parts: []const []const u8) ![]u8 {
    return std.fs.path.join(a, parts);
}

fn rewriteVersion(a: Allocator, zon: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, zon, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) try out.append(a, '\n');
        first = false;
        const trimmed = std.mem.trimStart(u8, line, " ");
        const lead = ".version = \"";
        if (std.mem.startsWith(u8, trimmed, lead)) {
            const rest = trimmed[lead.len..];
            const end = std.mem.indexOfScalar(u8, rest, '"') orelse {
                try out.appendSlice(a, line);
                continue;
            };
            try out.appendSlice(a, line[0 .. line.len - rest.len]);
            try out.appendSlice(a, "0.0.0-check");
            try out.appendSlice(a, rest[end..]);
        } else {
            try out.appendSlice(a, line);
        }
    }
    return out.items;
}

fn copyTree(a: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const st = try cwd.statFile(io, src, .{});
    if (st.kind == .directory) {
        try cwd.createDirPath(io, dst);
        var dir = try cwd.openDir(io, src, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            try copyTree(a, io, try join(a, &.{ src, entry.name }), try join(a, &.{ dst, entry.name }));
        }
        return;
    }
    const body = try cwd.readFileAlloc(io, src, a, .limited(64 << 20));
    try cwd.writeFile(io, .{ .sub_path = dst, .data = body });
}
