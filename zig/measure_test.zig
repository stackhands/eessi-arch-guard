const std = @import("std");
const linux = std.os.linux;
const common = @import("zig_common");
const main = @import("main.zig");
const guard = @import("guard.zig");
const envmap = @import("envmap.zig");

const sys = common.sys;
const fsx = common.fsx;
const Allocator = std.mem.Allocator;

fn countBytes(s: []const u8) usize {
    var n: usize = 0;
    for (s) |_| n += 1;
    return n;
}

fn countCpuCap() usize {
    var n: usize = 0;
    var outer: usize = 0;
    while (outer < 16) : (outer += 1) {
        var inner: usize = 0;
        while (inner < 1024) : (inner += 1) n += 1024;
    }
    return n;
}

fn listed(flags: []const []const u8, name: []const u8) bool {
    for (flags) |flag| if (std.mem.eql(u8, flag, name)) return true;
    return false;
}

fn lineAt(body: []const u8, prefix: []const u8) ?[]const u8 {
    const at = std.mem.find(u8, body, prefix) orelse return null;
    const rest = body[at..];
    const nl = std.mem.findScalar(u8, rest, '\n') orelse return null;
    return rest[0 .. nl + 1];
}

fn lineHolding(body: []const u8, needle: []const u8) ?[]const u8 {
    const at = std.mem.find(u8, body, needle) orelse return null;
    var start = at;
    while (start > 0 and body[start - 1] != '\n') start -= 1;
    const nl = std.mem.findScalar(u8, body[at..], '\n') orelse return null;
    return body[start .. at + nl + 1];
}

fn scratch(a: Allocator, name: []const u8) ![]const u8 {
    const tag = try std.fmt.allocPrint(a, "eag-{s}", .{name});
    defer a.free(tag);
    const base = try @import("scratch_test.zig").alloc(a, tag);
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    return base;
}

fn writeRepeat(fd: i32, byte: u8, n: usize) !void {
    var chunk: [64 * 1024]u8 = undefined;
    @memset(&chunk, byte);
    var left = n;
    while (left > 0) {
        const take = @min(left, chunk.len);
        try sys.writeAll(fd, chunk[0..take]);
        left -= take;
    }
}

fn writeGap(fd: i32, n: usize) !void {
    if (n == 0) return;
    if (n == 1) {
        try sys.writeAll(fd, "\n");
        return;
    }
    try writeRepeat(fd, 'q', n - 1);
    try sys.writeAll(fd, "\n");
}

const Piece = union(enum) { bytes: []const u8, gap: usize };

fn writePieces(path: []const u8, pieces: []const Piece) !usize {
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
    defer sys.close(fd);
    var total: usize = 0;
    for (pieces) |piece| switch (piece) {
        .bytes => |b| {
            try sys.writeAll(fd, b);
            total += countBytes(b);
        },
        .gap => |n| {
            try writeGap(fd, n);
            total += n;
        },
    };
    return total;
}

fn readSize(path: []const u8) !usize {
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .NOFOLLOW = true }, 0);
    defer sys.close(fd);
    var total: usize = 0;
    var buf: [64 * 1024]u8 = undefined;
    while (true) {
        const n = try sys.read(fd, &buf);
        if (n == 0) break;
        total += n;
    }
    return total;
}

fn expectFlags(flags: []const []const u8, want: []const []const u8, absent: []const []const u8) !void {
    for (want) |name| try std.testing.expect(listed(flags, name));
    for (absent) |name| try std.testing.expect(!listed(flags, name));
}

test "a counted prolog line of 4094 bytes is kept and 4095 is left out" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const limit: usize = 4094;

    const export_prefix = "export V=";
    const export_n = limit - countBytes(export_prefix) - 1;
    const exact = try a.alloc(u8, export_n);
    @memset(exact, 'x');
    const over = try a.alloc(u8, export_n + 1);
    @memset(over, 'y');
    const exact_line = try std.mem.concat(a, u8, &.{ export_prefix, exact, "\n" });
    const over_prefix = "export W=";
    const over_line = try std.mem.concat(a, u8, &.{ over_prefix, over, "\n" });
    try std.testing.expectEqual(limit, countBytes(exact_line));
    try std.testing.expectEqual(limit + 1, countBytes(over_line));

    const unset_prefix = "unset ";
    const unset_n = limit - countBytes(unset_prefix) - 1;
    const exact_unset = try a.alloc(u8, unset_n);
    exact_unset[0] = 'U';
    @memset(exact_unset[1..], 'A');
    const over_unset = try a.alloc(u8, unset_n + 1);
    over_unset[0] = 'U';
    @memset(over_unset[1..], 'B');
    const exact_unset_line = try std.mem.concat(a, u8, &.{ unset_prefix, exact_unset, "\n" });
    const over_unset_line = try std.mem.concat(a, u8, &.{ unset_prefix, over_unset, "\n" });
    try std.testing.expectEqual(limit, countBytes(exact_unset_line));
    try std.testing.expectEqual(limit + 1, countBytes(over_unset_line));

    const conf = try std.fmt.allocPrint(a, "[[env]]\ntarget = x86_64/amd/*\nset.KEEP = yes\nset.V = {s}\nset.W = {s}\nunset = {s},{s},SHORT\n", .{ exact, over, exact_unset, over_unset });
    const rules = try main.parseEnvRules(a, conf);
    var env: envmap.Map = .empty;
    try env.put(a, "EESSI_SOFTWARE_SUBDIR", "x86_64/amd/zen4");
    try env.put(a, "SHORT", "1");
    try env.put(a, exact_unset, "1");
    try env.put(a, over_unset, "1");
    try env.put(a, "W", "short");

    var bound: guard.Outcome = .{ .kind = .reloaded };
    try bound.changes.put(a, "PATH", "/usr/bin");
    try main.applyEnvRules(a, rules, &bound, env, false, true);
    try std.testing.expectEqualStrings("yes", bound.changes.get("KEEP").?.?);
    try std.testing.expectEqual(countBytes(exact), countBytes(bound.changes.get("V").?.?));
    try std.testing.expect(!bound.changes.contains("W"));
    try std.testing.expect(bound.changes.get("SHORT").? == null);
    try std.testing.expect(bound.changes.get(exact_unset).? == null);
    try std.testing.expect(!bound.changes.contains(over_unset));
    try std.testing.expectEqualStrings("/usr/bin", bound.changes.get("PATH").?.?);
    const prolog = try envmap.render(a, bound.changes, null, false, false);
    try std.testing.expectEqual(limit, countBytes(lineAt(prolog, export_prefix).?));
    try std.testing.expectEqual(limit, countBytes(lineHolding(prolog, exact_unset).?));
    try std.testing.expect(std.mem.find(u8, prolog, "export KEEP=yes\n") != null);
    try std.testing.expect(std.mem.find(u8, prolog, "export PATH=/usr/bin\n") != null);
    try std.testing.expect(std.mem.find(u8, prolog, "unset SHORT\n") != null);
    try std.testing.expect(std.mem.find(u8, prolog, over) == null);
    try std.testing.expect(std.mem.find(u8, prolog, over_unset) == null);

    var loose: guard.Outcome = .{ .kind = .reloaded };
    try main.applyEnvRules(a, rules, &loose, env, false, false);
    try std.testing.expectEqual(countBytes(over), countBytes(loose.changes.get("W").?.?));
    try std.testing.expect(loose.changes.get(over_unset).? == null);
    const shell = try envmap.render(a, loose.changes, null, true, false);
    try std.testing.expect(countBytes(lineAt(shell, over_prefix).?) > limit);
    try std.testing.expect(countBytes(lineHolding(shell, over_unset).?) > limit);
    try std.testing.expect(std.mem.find(u8, shell, over) != null);
    try std.testing.expect(std.mem.find(u8, shell, over_unset) != null);
}

test "a short flags file keeps a final line that has no newline" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try scratch(a, "short-flags");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/cpuinfo", .{base});
    const body = "flags : alpha beta\nflags : alpha gamma";
    const written = try writePieces(path, &.{.{ .bytes = body }});
    const sized = try readSize(path);
    try std.testing.expectEqual(countBytes(body), written);
    try std.testing.expectEqual(written, sized);
    try std.testing.expect(sized < countCpuCap());
    const flags = guard.readCpuFlags(a, path);
    try expectFlags(flags, &.{"alpha"}, &.{ "beta", "gamma" });
}

test "a cpuinfo file that ends at 16777216 bytes keeps its last flags line" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cap = countCpuCap();
    try std.testing.expectEqual(@as(usize, 16777216), cap);
    const base = try scratch(a, "eof-flags");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/cpuinfo", .{base});
    const line1 = "flags : alpha beta\n";
    const line2 = "flags : alpha gamma";
    const gap = cap - countBytes(line1) - countBytes(line2);
    const written = try writePieces(path, &.{
        .{ .bytes = line1 },
        .{ .gap = gap },
        .{ .bytes = line2 },
    });
    const sized = try readSize(path);
    try std.testing.expectEqual(cap, written);
    try std.testing.expectEqual(cap, sized);
    const flags = guard.readCpuFlags(a, path);
    try expectFlags(flags, &.{"alpha"}, &.{ "beta", "gamma" });
}

test "a flags line cut at 16777216 bytes is left out and the earlier line stays" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cap = countCpuCap();
    const base = try scratch(a, "cut-flags");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/cpuinfo", .{base});
    const line1 = "flags : alpha beta\n";
    const partial = "flags : alpha gam";
    const extra = "ma\n";
    const gap = cap - countBytes(line1) - countBytes(partial);
    const written = try writePieces(path, &.{
        .{ .bytes = line1 },
        .{ .gap = gap },
        .{ .bytes = partial },
        .{ .bytes = extra },
    });
    const sized = try readSize(path);
    try std.testing.expectEqual(cap + countBytes(extra), written);
    try std.testing.expectEqual(written, sized);
    const flags = guard.readCpuFlags(a, path);
    try expectFlags(flags, &.{ "alpha", "beta" }, &.{ "gam", "gamma" });
}

test "a flags line whose newline is byte 16777216 is kept and the next line is not read" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cap = countCpuCap();
    const base = try scratch(a, "bound-flags");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/cpuinfo", .{base});
    const line1 = "flags : alpha beta\n";
    const bound = "flags : alpha\n";
    const poison = "flags : poison\n";
    const gap = cap - countBytes(line1) - countBytes(bound);
    const written = try writePieces(path, &.{
        .{ .bytes = line1 },
        .{ .gap = gap },
        .{ .bytes = bound },
        .{ .bytes = poison },
    });
    const sized = try readSize(path);
    try std.testing.expectEqual(cap + countBytes(poison), written);
    try std.testing.expectEqual(written, sized);
    const flags = guard.readCpuFlags(a, path);
    try expectFlags(flags, &.{"alpha"}, &.{ "beta", "poison" });
}
